package procesador

// Escenarios del procesador con el codec y el registro de cobros reales (bbolt en un directorio temporal) y
// Redis, Kafka y el Registry simulados en memoria. Una "caída" es un failpoint cuya acción devuelve un
// error: el procesamiento se abandona sin commit, como cuando el pod muere. "Reiniciar" crea un procesador
// nuevo sobre el mismo Redis, registro y Kafka, como el pod que vuelve a arrancar y recibe otra vez el
// mensaje sin commit. La prueba equivalente contra el clúster es practica3/scripts/test-duplicates.sh

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/hamba/avro/v2"

	"ticketera/pagos/internal/codec"
	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/idempotencia"
	"ticketera/pagos/internal/ledger"
	"ticketera/pagos/internal/pasarela"
	"ticketera/pagos/internal/registro"
)

const (
	dirEsquemas    = "../../../../schemas"
	idV1           = 11
	idV2           = 12
	idIncompatible = 13
	idPago         = 21
	idDLQ          = 31
	topicoOrdenes  = "ordenes.creadas"
	topicoPagos    = "pagos.procesados"
	topicoDLQ      = "ordenes.dlq"
)

var errCaida = errors.New("caída simulada del pod")

// ---------- Registry simulado ----------

type registroFalso struct {
	porID map[int]string
	caido error
}

func (r *registroFalso) EsquemaPorID(_ context.Context, id int) (string, error) {
	if r.caido != nil {
		return "", r.caido
	}
	if s, ok := r.porID[id]; ok {
		return s, nil
	}
	return "", registro.ErrNoEncontrado
}

func (r *registroFalso) IDDeEsquema(_ context.Context, subject, _ string) (int, error) {
	switch subject {
	case topicoPagos + "-value":
		return idPago, nil
	case topicoDLQ + "-value":
		return idDLQ, nil
	}
	return 0, registro.ErrNoEncontrado
}

// ---------- Redis simulado: misma semántica que los comandos y scripts de idempotencia.Redis ----------

type redisFalso struct {
	mu     sync.Mutex
	claves map[string]string
	leases map[string]string
	caido  error
}

func (r *redisFalso) Reservar(_ context.Context, clave string, v idempotencia.Valor) (bool, idempotencia.Valor, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.caido != nil {
		return false, idempotencia.Valor{}, r.caido
	}
	actual, ok := r.claves[clave]
	if !ok {
		r.claves[clave] = v.Texto()
		return true, v, nil
	}
	val, err := idempotencia.ParsearValor(actual)
	return false, val, err
}

func (r *redisFalso) Finalizar(_ context.Context, clave string, v idempotencia.Valor) (bool, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.caido != nil {
		return false, r.caido
	}
	if actual, ok := r.claves[clave]; ok {
		a, err := idempotencia.ParsearValor(actual)
		if err != nil || !a.MismaOrden(v) {
			return false, nil
		}
	}
	r.claves[clave] = v.Texto()
	return true, nil
}

func (r *redisFalso) TomarLease(_ context.Context, clave, token string) (bool, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.caido != nil {
		return false, r.caido
	}
	if _, ok := r.leases[clave]; ok {
		return false, nil
	}
	r.leases[clave] = token
	return true, nil
}

func (r *redisFalso) RenovarLease(_ context.Context, clave, token string) (bool, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.caido != nil {
		return false, r.caido
	}
	actual, ok := r.leases[clave]
	if !ok {
		r.leases[clave] = token
		return true, nil
	}
	return actual == token, nil
}

func (r *redisFalso) SoltarLease(_ context.Context, clave, token string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.leases[clave] == token {
		delete(r.leases, clave)
	}
	return nil
}

func (r *redisFalso) estado(t *testing.T, clave string) idempotencia.Estado {
	t.Helper()
	r.mu.Lock()
	defer r.mu.Unlock()
	actual, ok := r.claves[clave]
	if !ok {
		return ""
	}
	v, err := idempotencia.ParsearValor(actual)
	if err != nil {
		t.Fatal(err)
	}
	return v.Estado
}

// ---------- Kafka simulado: publica en memoria y anota los commits ----------

type publicado struct {
	clave, valor []byte
}

type kafkaFalso struct {
	mu             sync.Mutex
	topicos        map[string][]publicado
	commits        []int64 // offset confirmado (offset del mensaje + 1)
	fallarPublicar map[string]int
	fallarCommit   int
}

func (k *kafkaFalso) Publicar(_ context.Context, topico string, clave, valor []byte) (Escrito, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.fallarPublicar[topico] > 0 {
		k.fallarPublicar[topico]--
		return Escrito{}, errors.New("NOT_ENOUGH_REPLICAS: el broker no confirmó")
	}
	k.topicos[topico] = append(k.topicos[topico], publicado{clave: clave, valor: valor})
	return Escrito{Offset: int64(len(k.topicos[topico]) - 1)}, nil
}

func (k *kafkaFalso) Confirmar(_ context.Context, m Mensaje) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.fallarCommit > 0 {
		k.fallarCommit--
		return errors.New("REBALANCE_IN_PROGRESS")
	}
	k.commits = append(k.commits, m.Offset+1)
	return nil
}

// ---------- Pasarela que cuenta los cobros ----------

type cobradorContado struct {
	pasarela.Simulada
	llamadas int
	alCobrar func(n int)
}

func (c *cobradorContado) Cobrar(ctx context.Context, o eventos.OrdenCreada, intento int) (string, *string, error) {
	c.llamadas++
	if c.alCobrar != nil {
		c.alCobrar(c.llamadas)
	}
	return c.Simulada.Cobrar(ctx, o, intento)
}

// ---------- Entorno ----------

type entorno struct {
	t      *testing.T
	esq    *codec.Esquemas
	reg    *registroFalso
	redis  *redisFalso
	kafka  *kafkaFalso
	led    *ledger.Ledger
	cob    *cobradorContado
	fps    *Failpoints
	proc   *Procesador
	offset int64
}

func nuevoEntorno(t *testing.T) *entorno {
	t.Helper()
	esq, err := codec.CargarEsquemas(dirEsquemas)
	if err != nil {
		t.Fatal(err)
	}
	texto := func(nombre string) string {
		b, err := os.ReadFile(filepath.Join(dirEsquemas, nombre))
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	led, err := ledger.Abrir(context.Background(), filepath.Join(t.TempDir(), "ledger.db"), 200*time.Millisecond, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = led.Close() })
	e := &entorno{
		t:   t,
		esq: esq,
		reg: &registroFalso{porID: map[int]string{
			idV1:           texto("OrdenCreada-v1.avsc"),
			idV2:           texto("OrdenCreada-v2.avsc"),
			idIncompatible: texto("incompatible/OrdenCreada-monto-string.avsc"),
		}},
		redis: &redisFalso{claves: map[string]string{}, leases: map[string]string{}},
		kafka: &kafkaFalso{topicos: map[string][]publicado{}, fallarPublicar: map[string]int{}},
		led:   led,
		cob:   &cobradorContado{Simulada: pasarela.Simulada{MontoMaximo: 1_000_000, PrefijoFalla: "falla-cobro-"}},
	}
	e.reiniciar()
	return e
}

func silencioso() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// reiniciar crea un procesador nuevo (codec sin caché) con el mismo Redis, registro y Kafka
func (e *entorno) reiniciar() {
	e.proc = Nuevo(Dependencias{
		Codec:        codec.Nuevo(e.reg, e.esq, topicoPagos+"-value", topicoDLQ+"-value"),
		Idempotencia: e.redis,
		Registro:     e.led,
		Publicador:   e.kafka,
		Confirmador:  e.kafka,
		Cobrador:     e.cob,
		Failpoints:   e.fps,
		Log:          silencioso(),
	}, Opciones{TopicoPagos: topicoPagos, TopicoDLQ: topicoDLQ, Grupo: "pagos", Propietario: "pod-prueba"})
}

// armarFailpoint configura un failpoint que "mata" el procesamiento en el punto, una sola vez
func (e *entorno) armarFailpoint(punto Punto, clave string) {
	e.fps = NuevosFailpoints(punto, clave, e.led, silencioso())
	e.fps.accion = func(context.Context) error { return errCaida }
	e.reiniciar()
}

func orden(clave string, monto int64) eventos.OrdenCreada {
	return eventos.OrdenCreada{
		OrdenID: eventos.OrdenIDPara(clave), EventoID: "EVT-PRUEBA-DUPLICADOS", Asiento: "DUP-F01-01",
		Monto: monto, Moneda: "GTQ", IdempotencyKey: clave, Fecha: "2026-12-13T18:00:00.000Z",
	}
}

// mensaje escribe la orden con v1, clave Kafka = ordenId, en el siguiente offset de la partición 0
func (e *entorno) mensaje(o eventos.OrdenCreada) Mensaje {
	e.t.Helper()
	cuerpo, err := avro.Marshal(e.esq.LectorOrden, o)
	if err != nil {
		e.t.Fatal(err)
	}
	return e.crudo([]byte(o.OrdenID), codec.Enmarcar(idV1, cuerpo))
}

func (e *entorno) crudo(clave, valor []byte) Mensaje {
	m := Mensaje{Topico: topicoOrdenes, Particion: 0, Offset: e.offset, Clave: clave, Valor: valor}
	e.offset++
	return m
}

// reentregar es el mismo mensaje (mismo offset) que Kafka vuelve a entregar porque no tuvo commit
func reentregar(m Mensaje) Mensaje { return m }

func (e *entorno) procesar(m Mensaje) error { return e.proc.Procesar(context.Background(), m) }

func (e *entorno) debeProcesar(m Mensaje) {
	e.t.Helper()
	if err := e.procesar(m); err != nil {
		e.t.Fatalf("Procesar(offset %d) = %v", m.Offset, err)
	}
}

func (e *entorno) debeFallar(m Mensaje, objetivo error) {
	e.t.Helper()
	err := e.procesar(m)
	if err == nil || (objetivo != nil && !errors.Is(err, objetivo)) {
		e.t.Fatalf("Procesar(offset %d) = %v; se esperaba %v", m.Offset, err, objetivo)
	}
}

func (e *entorno) pagos() []eventos.PagoProcesado {
	e.t.Helper()
	var r []eventos.PagoProcesado
	for _, p := range e.kafka.topicos[topicoPagos] {
		var pago eventos.PagoProcesado
		e.decodificar(idPago, e.esq.Pago, p.valor, &pago)
		if string(p.clave) != pago.OrdenID {
			e.t.Errorf("la clave Kafka de PagoProcesado debe ser el ordenId: %q", p.clave)
		}
		r = append(r, pago)
	}
	return r
}

func (e *entorno) dlqs() []eventos.OrdenDLQ {
	e.t.Helper()
	var r []eventos.OrdenDLQ
	for _, p := range e.kafka.topicos[topicoDLQ] {
		var d eventos.OrdenDLQ
		e.decodificar(idDLQ, e.esq.DLQ, p.valor, &d)
		r = append(r, d)
	}
	return r
}

func (e *entorno) decodificar(idEsperado int, esquema avro.Schema, valor []byte, destino any) {
	e.t.Helper()
	id, cuerpo, err := codec.Desenmarcar(valor)
	if err != nil || id != idEsperado {
		e.t.Fatalf("cabecera: id %d, error %v; se esperaba el id %d", id, err, idEsperado)
	}
	if err := avro.Unmarshal(esquema, cuerpo, destino); err != nil {
		e.t.Fatal(err)
	}
}

func (e *entorno) cobros(clave string) int {
	e.t.Helper()
	n, err := e.led.ContarCobros(context.Background(), clave, "")
	if err != nil {
		e.t.Fatal(err)
	}
	return n
}

func (e *entorno) confirmado(m Mensaje) bool {
	for _, c := range e.kafka.commits {
		if c == m.Offset+1 {
			return true
		}
	}
	return false
}

// verificarUnCobro revisa el criterio de la prueba de duplicados: un cobro, un PagoProcesado, Redis
// COMPLETADO y el cobro marcado como publicado
func (e *entorno) verificarUnCobro(clave string) eventos.PagoProcesado {
	e.t.Helper()
	if n := e.cobros(clave); n != 1 {
		e.t.Fatalf("cobros registrados = %d; debe ser exactamente 1", n)
	}
	if e.cob.llamadas != 1 {
		e.t.Fatalf("la pasarela se llamó %d veces; debe ser 1", e.cob.llamadas)
	}
	pagos := e.pagos()
	if len(pagos) != 1 {
		e.t.Fatalf("PagoProcesado publicados = %d; debe ser 1", len(pagos))
	}
	if est := e.redis.estado(e.t, clave); est != idempotencia.Completado {
		e.t.Errorf("Redis = %q; debe ser COMPLETADO", est)
	}
	s, err := e.led.Consultar(context.Background(), clave, "")
	if err != nil || s.Cobro == nil || !s.Cobro.Publicado || s.Cobro.PagoID != pagos[0].PagoID {
		e.t.Errorf("registro = %+v %v", s.Cobro, err)
	}
	if len(e.dlqs()) != 0 {
		e.t.Errorf("no debe haber mensajes en la DLQ: %+v", e.dlqs())
	}
	return pagos[0]
}

// ---------- Escenarios ----------

func TestCaminoFeliz(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("clave-feliz-0001", 35000)
	m := e.mensaje(o)
	e.debeProcesar(m)

	pago := e.verificarUnCobro(o.IdempotencyKey)
	if pago.Estado != eventos.PagoAprobado || pago.Monto != 35000 || pago.Moneda != "GTQ" || pago.OrdenID != o.OrdenID ||
		pago.IdempotencyKey != o.IdempotencyKey || pago.Motivo != nil {
		t.Errorf("PagoProcesado = %+v", pago)
	}
	if !e.confirmado(m) || len(e.kafka.commits) != 1 {
		t.Errorf("commits = %v", e.kafka.commits)
	}
	if len(e.redis.leases) != 0 {
		t.Errorf("el lease debe soltarse al terminar: %v", e.redis.leases)
	}
}

func TestCienDuplicadosUnSoloCobro(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("dup-clave-0001", 35000)
	for range 100 {
		e.debeProcesar(e.mensaje(o))
	}
	e.verificarUnCobro(o.IdempotencyKey)
	if len(e.kafka.commits) != 100 {
		t.Errorf("los 100 offsets deben confirmarse: %d", len(e.kafka.commits))
	}
	if d := e.proc.Metricas().Duplicados.Load(); d != 99 {
		t.Errorf("duplicados ignorados = %d; deben ser 99", d)
	}
}

// Pregunta de la matriz de decisiones: ¿qué pasa si el consumidor cae después de cobrar y antes del offset?
func TestCaidaDespuesDeCobrarYAntesDePublicar(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("dup-despues-cobro", 35000)
	e.armarFailpoint(DespuesDeCobro, o.IdempotencyKey)
	m := e.mensaje(o)
	e.debeFallar(m, errCaida)

	if e.confirmado(m) || len(e.pagos()) != 0 {
		t.Fatal("tras la caída no puede haber commit ni PagoProcesado")
	}
	if e.cobros(o.IdempotencyKey) != 1 || e.redis.estado(t, o.IdempotencyKey) != idempotencia.EnProceso {
		t.Fatal("el cobro debe estar registrado y Redis en EN_PROCESO")
	}

	// El pod murió con SIGKILL: su lease sigue en Redis hasta vencer
	e.redis.leases[o.IdempotencyKey] = "pod-muerto-token"
	e.reiniciar()
	e.debeFallar(reentregar(m), ErrLeaseOcupado)
	if e.confirmado(m) {
		t.Fatal("con el lease ajeno no se confirma")
	}

	delete(e.redis.leases, o.IdempotencyKey) // venció el PX del lease
	e.debeProcesar(reentregar(m))
	e.verificarUnCobro(o.IdempotencyKey)
	if !e.confirmado(m) {
		t.Error("tras completar debe confirmarse el offset")
	}
	for range 99 {
		e.debeProcesar(e.mensaje(o))
	}
	e.verificarUnCobro(o.IdempotencyKey)
}

func TestCaidaAntesDelCommit(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("dup-antes-commit", 35000)
	e.armarFailpoint(AntesDeCommit, o.IdempotencyKey)
	m := e.mensaje(o)
	e.debeFallar(m, errCaida)
	if e.confirmado(m) {
		t.Fatal("no debía confirmarse")
	}
	primero := e.verificarUnCobro(o.IdempotencyKey) // ya publicado y COMPLETADO

	e.reiniciar()
	e.debeProcesar(reentregar(m))
	if !e.confirmado(m) {
		t.Fatal("la reentrega debe confirmarse")
	}
	if p := e.verificarUnCobro(o.IdempotencyKey); p.PagoID != primero.PagoID {
		t.Error("el pagoId no puede cambiar")
	}
}

func TestCaidaAntesDeCobrar(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("dup-antes-cobro", 35000)
	e.armarFailpoint(AntesDeCobro, o.IdempotencyKey)
	m := e.mensaje(o)
	e.debeFallar(m, errCaida)
	if e.cobros(o.IdempotencyKey) != 0 || e.cob.llamadas != 0 {
		t.Fatal("no debía cobrarse")
	}
	e.reiniciar()
	e.debeProcesar(reentregar(m))
	e.verificarUnCobro(o.IdempotencyKey)
}

func TestClaveBorradaDeRedisNoCobraOtraVez(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("dup-sin-redis-01", 35000)
	e.debeProcesar(e.mensaje(o))
	delete(e.redis.claves, o.IdempotencyKey) // FLUSHDB, TTL vencido o reinicio de Redis sin AOF

	e.debeProcesar(e.mensaje(o))
	e.verificarUnCobro(o.IdempotencyKey)
}

func TestRegistroPerdidoConRedisCompletadoNoCobra(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("dup-sin-ledger-1", 35000)
	e.redis.claves[o.IdempotencyKey] = idempotencia.Valor{
		Estado: idempotencia.Completado, OrdenID: o.OrdenID, Huella: o.Huella()}.Texto()
	m := e.mensaje(o)
	e.debeProcesar(m)
	if e.cob.llamadas != 0 || e.cobros(o.IdempotencyKey) != 0 || len(e.pagos()) != 0 {
		t.Error("sin registro, Redis COMPLETADO no debe llevar a otro cobro")
	}
	if !e.confirmado(m) {
		t.Error("el mensaje se ignora y se confirma")
	}
}

func TestRedisCaidoNoCobraNiConfirma(t *testing.T) {
	e := nuevoEntorno(t)
	e.redis.caido = errors.New("dial tcp redis:6379: connection refused")
	o := orden("redis-caido-0001", 35000)
	m := e.mensaje(o)
	e.debeFallar(m, nil)
	if e.cob.llamadas != 0 || e.confirmado(m) || len(e.dlqs()) != 0 {
		t.Fatal("con Redis caído se reintenta: ni cobro, ni commit, ni DLQ")
	}
	e.redis.caido = nil
	e.debeProcesar(reentregar(m))
	e.verificarUnCobro(o.IdempotencyKey)
}

// Misma idempotencyKey con otros datos del cobro (monto o asiento): conflicto, a la DLQ, sin tocar el cobro
func TestConflictoProduceDLQ(t *testing.T) {
	for nombre, cambiar := range map[string]func(*eventos.OrdenCreada){
		"otro monto":   func(o *eventos.OrdenCreada) { o.Monto = 99 },
		"otro asiento": func(o *eventos.OrdenCreada) { o.Asiento = "OTRO-ASIENTO" },
	} {
		t.Run(nombre, func(t *testing.T) {
			e := nuevoEntorno(t)
			o := orden("clave-conflicto-01", 35000)
			e.debeProcesar(e.mensaje(o))
			otra := o
			cambiar(&otra)
			m := e.mensaje(otra)
			e.debeProcesar(m)

			dlq := e.dlqs()
			if len(dlq) != 1 || dlq[0].TipoError != eventos.ErrorConflicto || !e.confirmado(m) {
				t.Fatalf("DLQ = %+v", dlq)
			}
			if e.cobros(o.IdempotencyKey) != 1 || e.cob.llamadas != 1 || len(e.pagos()) != 1 {
				t.Error("el conflicto no cobra ni publica otra vez")
			}
			if e.redis.estado(t, o.IdempotencyKey) != idempotencia.Completado {
				t.Error("la clave sigue COMPLETADO con los datos de la primera orden")
			}
		})
	}
}

func TestTresFallasVanALaDLQ(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("falla-cobro-siempre", 35000)
	m := e.mensaje(o)
	e.debeProcesar(m)

	dlq := e.dlqs()
	if len(dlq) != 1 {
		t.Fatalf("DLQ = %+v", dlq)
	}
	d := dlq[0]
	if d.TipoError != eventos.ErrorCobroFallido || d.Intentos != MaxIntentosCobro || d.GrupoConsumidor != "pagos" ||
		d.TopicoOrigen != topicoOrdenes || d.OffsetOrigen != m.Offset || d.OrdenID == nil || *d.OrdenID != o.OrdenID ||
		d.IdempotencyKey == nil || *d.IdempotencyKey != o.IdempotencyKey || !bytes.Equal(d.PayloadOriginal, m.Valor) {
		t.Errorf("OrdenDLQ = %+v", d)
	}
	if e.cob.llamadas != 3 || e.cobros(o.IdempotencyKey) != 0 || len(e.pagos()) != 0 {
		t.Errorf("llamadas %d, cobros %d, pagos %d", e.cob.llamadas, e.cobros(o.IdempotencyKey), len(e.pagos()))
	}
	if e.redis.estado(t, o.IdempotencyKey) != idempotencia.EnDLQ || !e.confirmado(m) {
		t.Error("Redis debe quedar EN_DLQ y el offset confirmado")
	}

	// Un duplicado de una orden en la DLQ se ignora: ni otro intento ni otro mensaje en la DLQ
	e.debeProcesar(e.mensaje(o))
	if e.cob.llamadas != 3 || len(e.dlqs()) != 1 {
		t.Error("el duplicado no debe reintentar ni repetir la DLQ")
	}
}

func TestDosFallasYAprueba(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("falla-cobro-2-orden", 35000)
	e.debeProcesar(e.mensaje(o))
	if n := e.cobros(o.IdempotencyKey); n != 1 || len(e.pagos()) != 1 || len(e.dlqs()) != 0 {
		t.Fatalf("cobros %d, pagos %d, dlq %d", n, len(e.pagos()), len(e.dlqs()))
	}
	if e.cob.llamadas != 3 || e.pagos()[0].Estado != eventos.PagoAprobado {
		t.Errorf("llamadas %d, pago %+v", e.cob.llamadas, e.pagos()[0])
	}
}

// Los intentos fallidos se cuentan en el registro: un reinicio entre fallas no da tres intentos nuevos
func TestLosIntentosSobrevivenAlReinicio(t *testing.T) {
	e := nuevoEntorno(t)
	e.proc.o.PausaReintento = time.Hour
	o := orden("falla-cobro-reinicio", 35000)
	m := e.mensaje(o)
	ctx, cancelar := context.WithCancel(context.Background())
	e.cob.alCobrar = func(int) { cancelar() } // el pod recibe SIGTERM durante la primera espera
	if err := e.proc.Procesar(ctx, m); !errors.Is(err, context.Canceled) {
		t.Fatalf("Procesar = %v", err)
	}
	e.cob.alCobrar = nil

	e.reiniciar()
	e.debeProcesar(reentregar(m))
	if e.cob.llamadas != 3 {
		t.Errorf("la pasarela se llamó %d veces; deben ser 3 en total", e.cob.llamadas)
	}
	if dlq := e.dlqs(); len(dlq) != 1 || dlq[0].Intentos != 3 {
		t.Errorf("DLQ = %+v", dlq)
	}
}

func TestFallaAlPublicarNoCobraOtraVez(t *testing.T) {
	e := nuevoEntorno(t)
	e.kafka.fallarPublicar[topicoPagos] = 1
	o := orden("kafka-falla-pago", 35000)
	m := e.mensaje(o)
	e.debeFallar(m, nil)
	if e.confirmado(m) || e.cobros(o.IdempotencyKey) != 1 {
		t.Fatal("sin confirmación de Kafka: el cobro queda registrado y el offset sin commit")
	}
	e.debeProcesar(reentregar(m))
	e.verificarUnCobro(o.IdempotencyKey)
}

func TestFallaAlPublicarEnLaDLQ(t *testing.T) {
	e := nuevoEntorno(t)
	e.kafka.fallarPublicar[topicoDLQ] = 1
	m := e.crudo([]byte("clave-cualquiera"), []byte(`{"ordenId":1}`))
	e.debeFallar(m, nil)
	if e.confirmado(m) {
		t.Fatal("sin ACK de la DLQ no hay commit")
	}
	e.debeProcesar(reentregar(m))
	if len(e.dlqs()) != 1 || !e.confirmado(m) {
		t.Error("al reintentar va a la DLQ y se confirma")
	}
}

func TestJSONSinEsquemaVaALaDLQ(t *testing.T) {
	e := nuevoEntorno(t)
	valor := []byte(`{"ordenId":1}`)
	m := e.crudo([]byte("9653e098-6060-32fc-ba6d-9e06276ecedc"), valor)
	e.debeProcesar(m)
	dlq := e.dlqs()
	if len(dlq) != 1 {
		t.Fatalf("DLQ = %+v", dlq)
	}
	d := dlq[0]
	if d.TipoError != eventos.ErrorDeserializacion || d.Intentos != 1 || d.IdempotencyKey != nil ||
		!bytes.Equal(d.PayloadOriginal, valor) || d.Error != "primer byte 0x7b en lugar del magic byte 0x00: JSON sin esquema" {
		t.Errorf("OrdenDLQ = %+v", d)
	}
	if !e.confirmado(m) || len(e.redis.claves) != 0 {
		t.Error("se confirma sin tocar Redis")
	}
}

func TestEsquemaIncompatibleVaALaDLQ(t *testing.T) {
	e := nuevoEntorno(t)
	m := e.crudo([]byte("x"), codec.Enmarcar(idIncompatible, []byte{0x02, 'a'}))
	e.debeProcesar(m)
	if dlq := e.dlqs(); len(dlq) != 1 || dlq[0].TipoError != eventos.ErrorDeserializacion {
		t.Errorf("DLQ = %+v", dlq)
	}
}

func TestRegistryCaidoSeReintentaSinDLQ(t *testing.T) {
	e := nuevoEntorno(t)
	e.reg.caido = errors.New("dial tcp apicurio-registry:8080: connection refused")
	o := orden("registry-caido-01", 35000)
	m := e.mensaje(o)
	e.debeFallar(m, nil)
	if len(e.dlqs()) != 0 || e.confirmado(m) {
		t.Fatal("un Registry caído no es motivo de DLQ")
	}
	e.reg.caido = nil
	e.debeProcesar(reentregar(m))
	e.verificarUnCobro(o.IdempotencyKey)
}

func TestOrdenInvalidaVaALaDLQ(t *testing.T) {
	casos := map[string]func(e *entorno) Mensaje{
		"monto cero": func(e *entorno) Mensaje { return e.mensaje(orden("monto-cero-0001", 0)) },
		"clave Kafka distinta del ordenId": func(e *entorno) Mensaje {
			m := e.mensaje(orden("clave-kafka-0001", 10))
			m.Clave = []byte("otra-clave")
			return m
		},
	}
	for nombre, armar := range casos {
		t.Run(nombre, func(t *testing.T) {
			e := nuevoEntorno(t)
			m := armar(e)
			e.debeProcesar(m)
			dlq := e.dlqs()
			if len(dlq) != 1 || dlq[0].TipoError != eventos.ErrorValidacion || !e.confirmado(m) {
				t.Fatalf("DLQ = %+v", dlq)
			}
			if dlq[0].OrdenID == nil || *dlq[0].OrdenID != string(m.Clave) {
				t.Errorf("el ordenId de la DLQ es la clave Kafka del mensaje: %v", dlq[0].OrdenID)
			}
			if e.cob.llamadas != 0 || len(e.redis.claves) != 0 {
				t.Error("una orden inválida no se reserva ni se cobra")
			}
		})
	}
}

func TestRechazoDeNegocioNoEsDLQ(t *testing.T) {
	e := nuevoEntorno(t)
	o := orden("monto-alto-0001", 2_000_000)
	e.debeProcesar(e.mensaje(o))
	pago := e.verificarUnCobro(o.IdempotencyKey)
	if pago.Estado != eventos.PagoRechazado || pago.Motivo == nil {
		t.Errorf("PagoProcesado = %+v", pago)
	}
}

func TestOrdenEscritaConV2(t *testing.T) {
	e := nuevoEntorno(t)
	v2, err := codec.Parsear(e.reg.porID[idV2])
	if err != nil {
		t.Fatal(err)
	}
	o := orden("orden-v2-000001", 35000)
	metodo := "TARJETA"
	cuerpo, err := avro.Marshal(v2, struct {
		OrdenID        string  `avro:"ordenId"`
		EventoID       string  `avro:"eventoId"`
		Asiento        string  `avro:"asiento"`
		Monto          int64   `avro:"monto"`
		Moneda         string  `avro:"moneda"`
		IdempotencyKey string  `avro:"idempotencyKey"`
		Fecha          string  `avro:"fecha"`
		MetodoPago     *string `avro:"metodoPago"`
	}{o.OrdenID, o.EventoID, o.Asiento, o.Monto, o.Moneda, o.IdempotencyKey, o.Fecha, &metodo})
	if err != nil {
		t.Fatal(err)
	}
	e.debeProcesar(e.crudo([]byte(o.OrdenID), codec.Enmarcar(idV2, cuerpo)))
	e.verificarUnCobro(o.IdempotencyKey)

	// v1 y v2 de la misma orden tienen la misma huella: metodoPago no forma parte de ella
	e.debeProcesar(e.mensaje(o))
	e.verificarUnCobro(o.IdempotencyKey)
}

func TestCommitRechazadoNoEsError(t *testing.T) {
	e := nuevoEntorno(t)
	e.kafka.fallarCommit = 1
	o := orden("commit-falla-001", 35000)
	e.debeProcesar(e.mensaje(o))
	if e.proc.Metricas().ConfirmacionesFallidas.Load() != 1 {
		t.Error("debía contarse la confirmación fallida")
	}
	e.debeProcesar(e.mensaje(o)) // la reentrega o el siguiente offset lo cubren
	e.verificarUnCobro(o.IdempotencyKey)
}
