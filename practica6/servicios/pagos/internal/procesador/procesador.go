// Package procesador decide qué hacer con cada mensaje de ordenes.creadas para que cada orden se cobre una
// sola vez, aunque el mensaje llegue repetido o el consumidor caiga a mitad del procesamiento.
//
// Orden de los pasos de un mensaje nuevo:
//
//  1. Leer OrdenCreada con el lector v1 y validarla. Si no se puede, el mensaje va a la DLQ.
//  2. Reservar la clave en Redis: SET pagos:idempotency:<clave> EN_PROCESO NX EX 86400.
//  3. Tomar el lease pagos:lease:<clave> (SET NX PX) con un token propio.
//  4. En una transacción del registro de cobros: revisar que no haya cobro y cobrar (cobro + publicado = 0).
//  5. Publicar PagoProcesado y esperar la confirmación de Kafka (acks=all); marcar publicado = 1.
//  6. Dejar la clave en COMPLETADO (conserva el TTL) y soltar el lease.
//  7. Commit del offset. Recién aquí el mensaje deja de reentregarse.
//
// Si la clave ya existía, el procesador no la descarta solo por eso: si Redis y el registro confirman un
// resultado terminado, ignora el mensaje y hace el commit; si el resultado está a medias (cobro sin publicar,
// o EN_PROCESO de un proceso que cayó), toma el lease y termina lo que faltaba sin volver a cobrar
package procesador

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/trace"

	"ticketera/pagos/internal/codec"
	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/idempotencia"
	"ticketera/pagos/internal/ledger"
	"ticketera/pagos/internal/pasarela"
)

// MaxIntentosCobro es la cantidad de fallas del cobro tras la cual la orden va a la DLQ
const MaxIntentosCobro = 3

// ErrLeaseOcupado indica que otro proceso está procesando la misma clave; el mensaje se reintenta más tarde
var ErrLeaseOcupado = errors.New("otro proceso tiene el lease de esta clave")

// Mensaje es un registro de ordenes.creadas
type Mensaje struct {
	Topico    string
	Particion int32
	Offset    int64
	Epoca     int32 // leader epoch del registro, para el commit
	Clave     []byte
	Valor     []byte
}

// Escrito dice dónde quedó un mensaje publicado
type Escrito struct {
	Particion int32
	Offset    int64
}

// Codec lee y escribe los eventos (paquete codec)
type Codec interface {
	DecodificarOrden(ctx context.Context, valor []byte) (eventos.OrdenCreada, error)
	CodificarPago(ctx context.Context, p eventos.PagoProcesado) ([]byte, error)
	CodificarDLQ(ctx context.Context, d eventos.OrdenDLQ) ([]byte, error)
}

// Idempotencia es la reserva y el lease en Redis (paquete idempotencia)
type Idempotencia interface {
	Reservar(ctx context.Context, clave string, v idempotencia.Valor) (bool, idempotencia.Valor, error)
	Finalizar(ctx context.Context, clave string, v idempotencia.Valor) (bool, error)
	TomarLease(ctx context.Context, clave, token string) (bool, error)
	RenovarLease(ctx context.Context, clave, token string) (bool, error)
	SoltarLease(ctx context.Context, clave, token string) error
}

// Registro es el registro durable de cobros (paquete ledger)
type Registro interface {
	Consultar(ctx context.Context, clave, ordenID string) (ledger.Situacion, error)
	IntentarCobro(ctx context.Context, o eventos.OrdenCreada, huella string, origen ledger.Origen, maxIntentos int,
		cobrar ledger.CobrarFunc) (ledger.Intento, error)
	MarcarPublicado(ctx context.Context, ordenID string) error
	MarcarEnDLQ(ctx context.Context, clave string) error
}

// Publicador escribe en Kafka y vuelve cuando el broker confirmó la escritura
type Publicador interface {
	Publicar(ctx context.Context, topico string, clave, valor []byte) (Escrito, error)
}

// Confirmador hace el commit del offset siguiente al mensaje
type Confirmador interface {
	Confirmar(ctx context.Context, m Mensaje) error
}

// Cobrador es la pasarela (paquete pasarela)
type Cobrador interface {
	Cobrar(ctx context.Context, o eventos.OrdenCreada, intento int) (string, *string, error)
}

// Dependencias del procesador
type Dependencias struct {
	Codec        Codec
	Idempotencia Idempotencia
	Registro     Registro
	Publicador   Publicador
	Confirmador  Confirmador
	Cobrador     Cobrador
	Failpoints   *Failpoints // nil: sin failpoint
	Observador   Observador  // nil: sin métricas
	Log          *slog.Logger
}

// Opciones del procesador
type Opciones struct {
	TopicoPagos    string
	TopicoDLQ      string
	Grupo          string
	PausaReintento time.Duration // espera tras la falla n del cobro: n × PausaReintento
	Propietario    string        // prefijo de los tokens del lease, por ejemplo el nombre del pod
	Reloj          func() time.Time
}

// Procesador procesa los mensajes de uno en uno; no es seguro llamarlo en paralelo
type Procesador struct {
	d Dependencias
	o Opciones
	m Metricas

	tipoDLQ string // tipo de error si el mensaje en curso terminó en la DLQ
}

// Nuevo crea el procesador
func Nuevo(d Dependencias, o Opciones) *Procesador {
	if o.Reloj == nil {
		o.Reloj = time.Now
	}
	if d.Observador == nil {
		d.Observador = sinObservador{}
	}
	return &Procesador{d: d, o: o}
}

// Metricas devuelve los contadores del procesador
func (p *Procesador) Metricas() *Metricas { return &p.m }

// Procesar lleva un mensaje hasta el commit de su offset. Devuelve nil cuando el offset quedó confirmado (o
// Kafka rechazó el commit, que se recupera solo). Con un error, el mensaje no se confirmó y hay que volver
// a procesarlo: el procesamiento es idempotente
func (p *Procesador) Procesar(ctx context.Context, m Mensaje) error {
	inicio := time.Now()
	p.tipoDLQ = ""
	err := p.procesar(ctx, m)
	if ctx.Err() == nil { // un apagado a mitad del mensaje no es un error del servicio
		p.d.Observador.Peticion(codigoDe(err, p.tipoDLQ), time.Since(inicio))
	}
	return err
}

func (p *Procesador) procesar(ctx context.Context, m Mensaje) error {
	p.m.Mensajes.Add(1)
	log := p.d.Log.With("particion", m.Particion, "offset", m.Offset)

	orden, err := p.d.Codec.DecodificarOrden(ctx, m.Valor)
	if err != nil {
		if !codec.EsDeserializacion(err) {
			return fmt.Errorf("leer OrdenCreada: %w", err)
		}
		return p.descartar(ctx, log, m, nil, eventos.ErrorDeserializacion, err)
	}
	log = log.With("ordenId", orden.OrdenID, "idempotencyKey", orden.IdempotencyKey)
	if err := validar(m, orden); err != nil {
		return p.descartar(ctx, log, m, &orden, eventos.ErrorValidacion, err)
	}

	clave := orden.IdempotencyKey
	huella := orden.Huella()
	propio := idempotencia.Valor{Estado: idempotencia.EnProceso, OrdenID: orden.OrdenID, Huella: huella}
	reservada, actual, err := p.d.Idempotencia.Reservar(ctx, clave, propio)
	if err != nil {
		return fmt.Errorf("reservar la clave en Redis: %w", err)
	}
	if reservada {
		log.InfoContext(ctx, "clave reservada en Redis con SET NX EX 86400", "redis", idempotencia.ClaveRedis(clave))
	} else {
		if !actual.MismaOrden(propio) {
			return p.descartar(ctx, log, m, &orden, eventos.ErrorConflicto,
				errors.New("la clave de idempotencia ya está reservada para una orden con otros datos"))
		}
		if actual.Estado != idempotencia.EnProceso {
			terminado, err := p.duplicadoTerminado(ctx, log, orden, actual)
			if err != nil {
				return err
			}
			if terminado {
				p.m.Duplicados.Add(1)
				return p.confirmar(ctx, log, m, clave)
			}
		}
		log.InfoContext(ctx, "la clave ya existe en Redis sin resultado terminado; se revisa el registro de cobros",
			"estadoRedis", string(actual.Estado))
	}

	token, err := p.nuevoToken()
	if err != nil {
		return err
	}
	tomado, err := p.d.Idempotencia.TomarLease(ctx, clave, token)
	if err != nil {
		return err
	}
	if !tomado {
		return fmt.Errorf("%w: %s; se reintenta cuando el lease se libere o venza", ErrLeaseOcupado,
			idempotencia.ClaveLease(clave))
	}
	defer p.soltar(ctx, log, clave, token)

	return p.resolver(ctx, log, m, orden, huella, token)
}

// duplicadoTerminado revisa en el registro un mensaje cuya clave Redis dice COMPLETADO o EN_DLQ. Devuelve
// true si se puede ignorar. Redis no es la prueba del resultado: el registro de cobros sí
func (p *Procesador) duplicadoTerminado(ctx context.Context, log *slog.Logger, orden eventos.OrdenCreada,
	actual idempotencia.Valor) (bool, error) {
	s, err := p.d.Registro.Consultar(ctx, orden.IdempotencyKey, orden.OrdenID)
	if errors.Is(err, ledger.ErrConflicto) {
		return false, nil // lo resuelve el camino con lease, que lo envía a la DLQ
	}
	if err != nil {
		return false, fmt.Errorf("consultar el registro de cobros: %w", err)
	}
	switch {
	case !s.Coincide(orden.IdempotencyKey, orden.OrdenID, actual.Huella):
		return false, nil // conflicto: lo resuelve el camino con lease, que lo envía a la DLQ
	case s.Cobro != nil && s.Cobro.Publicado:
		log.InfoContext(ctx, "evento duplicado: la clave ya existe y el registro de cobros tiene el resultado publicado; se ignora",
			"estadoRedis", string(actual.Estado), "pagoId", s.Cobro.PagoID)
		return true, nil
	case s.Cobro == nil && s.Fallos != nil && s.Fallos.EnDLQ:
		log.InfoContext(ctx, "evento duplicado de una orden que ya está en la DLQ; se ignora", "estadoRedis", string(actual.Estado))
		return true, nil
	case s.Cobro == nil && s.Fallos == nil:
		log.ErrorContext(ctx, "Redis marca la clave como terminada pero el registro de cobros no la tiene: no se cobra otra vez; "+
			"revisar el volumen del registro", "estadoRedis", string(actual.Estado))
		return true, nil
	}
	return false, nil // quedó algo a medias (por ejemplo, cobro sin publicar): se completa con el lease
}

// resolver completa el procesamiento con el lease tomado, siguiendo lo que diga el registro de cobros
func (p *Procesador) resolver(ctx context.Context, log *slog.Logger, m Mensaje, orden eventos.OrdenCreada,
	huella, token string) error {
	clave := orden.IdempotencyKey
	s, err := p.d.Registro.Consultar(ctx, clave, orden.OrdenID)
	if errors.Is(err, ledger.ErrConflicto) || (err == nil && !s.Coincide(clave, orden.OrdenID, huella)) {
		return p.descartar(ctx, log, m, &orden, eventos.ErrorConflicto, ledger.ErrConflicto)
	}
	if err != nil {
		return fmt.Errorf("consultar el registro de cobros: %w", err)
	}

	cobro := s.Cobro
	switch {
	case cobro != nil:
		log.InfoContext(ctx, "el registro de cobros ya tiene el cobro de esta orden; no se cobra otra vez",
			"pagoId", cobro.PagoID, "publicado", cobro.Publicado)
		if cobro.Publicado {
			p.m.Duplicados.Add(1) // por ejemplo, tras borrar la clave de Redis
		}
	case s.Fallos != nil && s.Fallos.EnDLQ:
		log.InfoContext(ctx, "la orden ya se envió a la DLQ; no se intenta otra vez")
		return p.cerrar(ctx, log, m, orden, huella, idempotencia.EnDLQ)
	default:
		if err := p.d.Failpoints.Alcanzar(ctx, AntesDeCobro, clave); err != nil {
			return err
		}
		intento, err := p.cobrar(ctx, log, m, orden, huella, token)
		if errors.Is(err, ledger.ErrConflicto) {
			return p.descartar(ctx, log, m, &orden, eventos.ErrorConflicto, err)
		}
		if err != nil {
			return err
		}
		switch {
		case intento.EnDLQ:
			return p.cerrar(ctx, log, m, orden, huella, idempotencia.EnDLQ)
		case intento.Agotado:
			return p.cobroFallido(ctx, log, m, orden, huella, intento)
		}
		cobro = intento.Cobro
		if intento.Nuevo {
			p.m.CobrosNuevos.Add(1)
			p.d.Observador.Pago(cobro.Estado)
			log.InfoContext(ctx, "cobro simulado registrado", "pagoId", cobro.PagoID, "estado", cobro.Estado, "intento", cobro.Intento)
			if err := p.d.Failpoints.Alcanzar(ctx, DespuesDeCobro, clave); err != nil {
				return err
			}
		}
	}

	if !cobro.Publicado {
		if err := p.publicarPago(ctx, log, token, cobro); err != nil {
			return err
		}
	}
	return p.cerrar(ctx, log, m, orden, huella, idempotencia.Completado)
}

// cobrar intenta el cobro hasta conseguir un resultado o juntar MaxIntentosCobro fallas, con una pausa
// creciente entre fallas. Cada intento es una transacción del registro y renueva antes el lease.
// Es el span manual de negocio de Pagos: contiene los intentos, las pausas y la latencia de la pasarela
func (p *Procesador) cobrar(ctx context.Context, log *slog.Logger, m Mensaje, orden eventos.OrdenCreada, huella,
	token string) (resultado ledger.Intento, err error) {
	ctx, span := otel.Tracer("ticketera/pagos/procesador").Start(ctx, "cobrar orden", trace.WithAttributes(
		attribute.String("ticketera.orden.id", orden.OrdenID),
		attribute.Int64("ticketera.pago.monto", orden.Monto),
		attribute.String("ticketera.pago.moneda", orden.Moneda)))
	defer func() { cerrarCobro(span, resultado, err) }()
	origen := ledger.Origen{Topico: m.Topico, Particion: m.Particion, Offset: m.Offset}
	cobrar := func(ctx context.Context, intento int) (ledger.ResultadoCobro, error) {
		estado, motivo, err := p.d.Cobrador.Cobrar(ctx, orden, intento)
		if errors.Is(err, pasarela.ErrFalla) {
			return ledger.ResultadoCobro{Falla: err}, nil
		}
		if err != nil {
			return ledger.ResultadoCobro{}, err
		}
		return ledger.ResultadoCobro{Estado: estado, Motivo: motivo}, nil
	}
	for {
		if err := p.renovar(ctx, orden.IdempotencyKey, token); err != nil {
			return ledger.Intento{}, err
		}
		r, err := p.d.Registro.IntentarCobro(ctx, orden, huella, origen, MaxIntentosCobro, cobrar)
		if err != nil {
			return ledger.Intento{}, err
		}
		if r.Falla == nil {
			return r, nil
		}
		span.AddEvent("falló el cobro", trace.WithAttributes(attribute.Int("ticketera.pago.intento", r.Intentos),
			attribute.String("error", r.Falla.Error())))
		log.WarnContext(ctx, "falló el cobro simulado", "intento", r.Intentos, "maxIntentos", MaxIntentosCobro, "error", r.Falla)
		if r.Intentos >= MaxIntentosCobro {
			r.Agotado = true
			return r, nil
		}
		if err := esperar(ctx, time.Duration(r.Intentos)*p.o.PausaReintento); err != nil {
			return ledger.Intento{}, err
		}
	}
}

// publicarPago publica el PagoProcesado del cobro registrado y, con la confirmación de Kafka, lo marca
// publicado. Un reenvío lleva el mismo pagoId y los mismos datos, guardados en el registro
func (p *Procesador) publicarPago(ctx context.Context, log *slog.Logger, token string, c *ledger.Cobro) error {
	valor, err := p.d.Codec.CodificarPago(ctx, eventos.PagoProcesado{
		OrdenID: c.OrdenID, IdempotencyKey: c.IdempotencyKey, PagoID: c.PagoID, Estado: c.Estado,
		Monto: c.Monto, Moneda: c.Moneda, Fecha: c.Fecha, Motivo: c.Motivo,
	})
	if err != nil {
		return fmt.Errorf("codificar PagoProcesado: %w", err)
	}
	if err := p.renovar(ctx, c.IdempotencyKey, token); err != nil {
		return err
	}
	escrito, err := p.d.Publicador.Publicar(ctx, p.o.TopicoPagos, []byte(c.OrdenID), valor)
	if err != nil {
		return fmt.Errorf("publicar PagoProcesado en %s (el cobro ya está registrado): %w", p.o.TopicoPagos, err)
	}
	if err := p.d.Registro.MarcarPublicado(ctx, c.OrdenID); err != nil {
		return fmt.Errorf("marcar el cobro como publicado: %w", err)
	}
	p.m.Publicados.Add(1)
	log.InfoContext(ctx, "PagoProcesado publicado y confirmado por Kafka", "pagoId", c.PagoID, "estado", c.Estado,
		"topico", p.o.TopicoPagos, "particionPago", escrito.Particion, "offsetPago", escrito.Offset)
	return nil
}

// cobroFallido envía la orden a la DLQ después de MaxIntentosCobro fallas del cobro
func (p *Procesador) cobroFallido(ctx context.Context, log *slog.Logger, m Mensaje, orden eventos.OrdenCreada,
	huella string, intento ledger.Intento) error {
	detalle := fmt.Sprintf("el cobro simulado falló %d veces; último error: %s", intento.Intentos, intento.UltimoError)
	if err := p.enviarDLQ(ctx, log, m, p.dlq(m, &orden, eventos.ErrorCobroFallido, detalle, intento.Intentos)); err != nil {
		return err
	}
	if err := p.d.Registro.MarcarEnDLQ(ctx, orden.IdempotencyKey); err != nil {
		return fmt.Errorf("marcar la orden en la DLQ en el registro de cobros: %w", err)
	}
	return p.cerrar(ctx, log, m, orden, huella, idempotencia.EnDLQ)
}

// cerrar deja la clave de Redis en su estado final y hace el commit
func (p *Procesador) cerrar(ctx context.Context, log *slog.Logger, m Mensaje, orden eventos.OrdenCreada, huella string,
	estado idempotencia.Estado) error {
	ok, err := p.d.Idempotencia.Finalizar(ctx, orden.IdempotencyKey,
		idempotencia.Valor{Estado: estado, OrdenID: orden.OrdenID, Huella: huella})
	if err != nil {
		return fmt.Errorf("dejar la clave en %s en Redis: %w", estado, err)
	}
	if !ok {
		log.ErrorContext(ctx, "la clave de Redis guarda otra orden; no se cambió su estado", "estado", string(estado))
	}
	return p.confirmar(ctx, log, m, orden.IdempotencyKey)
}

// descartar envía a la DLQ un mensaje que no se puede procesar (deserialización, validación o conflicto)
// y hace el commit. No toca Redis ni el registro de cobros
func (p *Procesador) descartar(ctx context.Context, log *slog.Logger, m Mensaje, orden *eventos.OrdenCreada,
	tipo string, causa error) error {
	if err := p.enviarDLQ(ctx, log, m, p.dlq(m, orden, tipo, causa.Error(), 1)); err != nil {
		return err
	}
	clave := ""
	if orden != nil {
		clave = orden.IdempotencyKey
	}
	return p.confirmar(ctx, log, m, clave)
}

// dlq arma el OrdenDLQ con el origen, el error y el valor original tal como llegó
func (p *Procesador) dlq(m Mensaje, orden *eventos.OrdenCreada, tipo, detalle string, intentos int) eventos.OrdenDLQ {
	d := eventos.OrdenDLQ{
		TopicoOrigen:    m.Topico,
		ParticionOrigen: m.Particion,
		OffsetOrigen:    m.Offset,
		GrupoConsumidor: p.o.Grupo,
		TipoError:       tipo,
		Error:           recortar(detalle, 1000),
		Intentos:        int32(intentos),
		Fecha:           eventos.FechaISO(p.o.Reloj()),
	}
	if m.Valor != nil {
		d.PayloadOriginal = append([]byte{}, m.Valor...)
	}
	if m.Clave != nil {
		k := string(m.Clave)
		d.OrdenID = &k
	}
	if orden != nil {
		clave := orden.IdempotencyKey
		d.IdempotencyKey = &clave
	}
	return d
}

// enviarDLQ publica en la DLQ y vuelve cuando Kafka lo confirmó. La clave es la del mensaje original
func (p *Procesador) enviarDLQ(ctx context.Context, log *slog.Logger, m Mensaje, d eventos.OrdenDLQ) error {
	valor, err := p.d.Codec.CodificarDLQ(ctx, d)
	if err != nil {
		return fmt.Errorf("codificar OrdenDLQ: %w", err)
	}
	escrito, err := p.d.Publicador.Publicar(ctx, p.o.TopicoDLQ, m.Clave, valor)
	if err != nil {
		return fmt.Errorf("publicar en %s: %w", p.o.TopicoDLQ, err)
	}
	p.m.DLQ.Add(1)
	p.tipoDLQ = d.TipoError
	log.WarnContext(ctx, "mensaje enviado a la DLQ", "tipoError", d.TipoError, "error", d.Error, "intentos", d.Intentos,
		"topico", p.o.TopicoDLQ, "particionDLQ", escrito.Particion, "offsetDLQ", escrito.Offset)
	return nil
}

// confirmar hace el commit del offset. Si Kafka no lo acepta no es un error del mensaje: ya está procesado,
// el commit de un offset posterior lo cubre y, si el consumidor cae antes, el mensaje se reentrega y la
// idempotencia lo ignora
func (p *Procesador) confirmar(ctx context.Context, log *slog.Logger, m Mensaje, clave string) error {
	if clave != "" {
		if err := p.d.Failpoints.Alcanzar(ctx, AntesDeCommit, clave); err != nil {
			return err
		}
	}
	if err := p.d.Confirmador.Confirmar(ctx, m); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		p.m.ConfirmacionesFallidas.Add(1)
		log.WarnContext(ctx, "Kafka no aceptó el commit; lo cubre el siguiente commit o se reentrega y se ignora", "error", err)
		return nil
	}
	p.m.Confirmados.Add(1)
	log.DebugContext(ctx, "offset confirmado", "siguienteOffset", m.Offset+1)
	return nil
}

func (p *Procesador) renovar(ctx context.Context, clave, token string) error {
	ok, err := p.d.Idempotencia.RenovarLease(ctx, clave, token)
	if err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("%w: el lease venció y lo tomó otro proceso", ErrLeaseOcupado)
	}
	return nil
}

// soltar libera el lease aunque el contexto del mensaje ya esté cancelado
func (p *Procesador) soltar(ctx context.Context, log *slog.Logger, clave, token string) {
	ctx, cancelar := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
	defer cancelar()
	if err := p.d.Idempotencia.SoltarLease(ctx, clave, token); err != nil {
		log.WarnContext(ctx, "no se pudo soltar el lease; vence solo", "error", err)
	}
}

// nuevoToken identifica al dueño de un lease: el propietario (nombre del pod) y 8 bytes aleatorios
func (p *Procesador) nuevoToken() (string, error) {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return p.o.Propietario + "-" + hex.EncodeToString(b[:]), nil
}

// validar aplica las reglas de la orden y revisa que la clave Kafka sea el ordenId
func validar(m Mensaje, o eventos.OrdenCreada) error {
	if err := o.Validar(); err != nil {
		return err
	}
	if string(m.Clave) != o.OrdenID {
		return fmt.Errorf("%w: la clave Kafka %q no es el ordenId", eventos.ErrOrdenInvalida, recortar(string(m.Clave), 64))
	}
	return nil
}

func esperar(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return ctx.Err()
	}
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}

func recortar(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}
