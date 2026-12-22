// Package consumidor conecta el procesador con Kafka usando franz-go: lee ordenes.creadas en el consumer
// group pagos, publica PagoProcesado y OrdenDLQ y hace el commit manual de cada offset.
//
// Reglas del bucle:
//   - enable.auto.commit = false (DisableAutoCommit): el único commit es el que hace el procesador al final.
//   - Los mensajes de una partición se procesan en orden y de uno en uno. Si uno falla, se reintenta el mismo
//     con espera creciente y no se pasa al siguiente: nunca se confirma un offset por delante de uno pendiente.
//   - BlockRebalanceOnPoll: un rebalanceo no quita particiones mientras se procesa lo que devolvió un poll.
//   - Un grupo nuevo empieza desde el principio del tópico (ConsumeResetOffset AtStart).
package consumidor

import (
	"context"
	"errors"
	"log/slog"
	"sync"
	"sync/atomic"
	"time"

	"github.com/twmb/franz-go/pkg/kgo"

	"ticketera/pagos/internal/procesador"
)

// Procesador procesa un mensaje y hace su commit; devuelve error si hay que reintentarlo
type Procesador interface {
	Procesar(ctx context.Context, m procesador.Mensaje) error
}

// Opciones del cliente de Kafka
type Opciones struct {
	Brokers     []string
	Grupo       string
	Topico      string
	ClientID    string
	SesionGrupo time.Duration // session.timeout.ms; corto para que una caída se note pronto
	EsperaMin   time.Duration // primera espera antes de reintentar un mensaje
	EsperaMax   time.Duration // espera máxima entre reintentos
	MaxPoll     int           // máximo de registros por poll
}

func (o *Opciones) completar() {
	if o.ClientID == "" {
		o.ClientID = "consumidor-pagos"
	}
	if o.SesionGrupo <= 0 {
		o.SesionGrupo = 15 * time.Second
	}
	if o.EsperaMin <= 0 {
		o.EsperaMin = 500 * time.Millisecond
	}
	if o.EsperaMax < o.EsperaMin {
		o.EsperaMax = 5 * time.Second
	}
	if o.MaxPoll <= 0 {
		o.MaxPoll = 100
	}
}

// Kafka es el cliente: consume, publica y confirma offsets
type Kafka struct {
	cl  *kgo.Client
	o   Opciones
	log *slog.Logger

	reintentos  atomic.Int64
	ultimoError atomic.Pointer[string]

	mu         sync.Mutex
	asignacion map[string][]int32
}

// Nuevo crea el cliente. No se conecta todavía: franz-go abre las conexiones al primer uso y las recupera
// solo si el broker se reinicia
func Nuevo(o Opciones, log *slog.Logger) (*Kafka, error) {
	o.completar()
	k := &Kafka{o: o, log: log, asignacion: map[string][]int32{}}
	cl, err := kgo.NewClient(
		kgo.SeedBrokers(o.Brokers...),
		kgo.ClientID(o.ClientID),
		// Consumo
		kgo.ConsumerGroup(o.Grupo),
		kgo.ConsumeTopics(o.Topico),
		kgo.DisableAutoCommit(),
		kgo.BlockRebalanceOnPoll(),
		kgo.ConsumeResetOffset(kgo.NewOffset().AtStart()),
		kgo.SessionTimeout(o.SesionGrupo),
		kgo.HeartbeatInterval(o.SesionGrupo/5),
		kgo.OnPartitionsAssigned(k.alAsignar),
		kgo.OnPartitionsRevoked(k.alQuitar("revocadas")),
		kgo.OnPartitionsLost(k.alQuitar("perdidas")),
		// Producción de PagoProcesado y OrdenDLQ: idempotente (por defecto en franz-go) y con acks=all
		kgo.RequiredAcks(kgo.AllISRAcks()),
		kgo.ProducerLinger(0),
		kgo.ProduceRequestTimeout(10*time.Second),
		kgo.RecordDeliveryTimeout(20*time.Second),
		kgo.WithLogger(registroKafka{log: log.With("componente", "kafka")}),
	)
	if err != nil {
		return nil, err
	}
	k.cl = cl
	return k, nil
}

// Ejecutar consume hasta que se cancela ctx. Al volver, los rebalanceos quedan permitidos; falta Cerrar
func (k *Kafka) Ejecutar(ctx context.Context, p Procesador) error {
	for {
		fetches := k.cl.PollRecords(ctx, k.o.MaxPoll)
		if fetches.IsClientClosed() || ctx.Err() != nil {
			k.cl.AllowRebalance()
			return nil
		}
		fetches.EachError(func(topico string, particion int32, err error) {
			k.anotarError(err)
			k.log.Warn("error al leer de Kafka; franz-go reintenta", "topico", topico, "particion", particion, "error", err)
		})
		var cancelado bool
		fetches.EachPartition(func(fp kgo.FetchTopicPartition) {
			for _, r := range fp.Records {
				if cancelado {
					return
				}
				if err := k.procesar(ctx, p, r); err != nil {
					cancelado = true // solo pasa si se canceló ctx: el resto del poll queda sin confirmar
				}
			}
		})
		k.cl.AllowRebalance()
		if cancelado {
			return nil
		}
	}
}

// procesar reintenta un mensaje hasta que el procesador lo confirma o se cancela ctx
func (k *Kafka) procesar(ctx context.Context, p Procesador, r *kgo.Record) error {
	m := procesador.Mensaje{
		Topico:    r.Topic,
		Particion: r.Partition,
		Offset:    r.Offset,
		Epoca:     r.LeaderEpoch,
		Clave:     r.Key,
		Valor:     r.Value,
	}
	espera := k.o.EsperaMin
	for intento := 1; ; intento++ {
		// Un span por intento: si el mensaje queda atascado, cada intento fallido ya se ve en la traza
		ctxIntento, span := iniciarProceso(ctx, r, k.o.Grupo, intento)
		err := p.Procesar(ctxIntento, m)
		Terminar(span, err)
		if err == nil {
			return nil
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		k.reintentos.Add(1)
		k.anotarError(err)
		k.log.WarnContext(ctxIntento, "no se pudo terminar el mensaje; se reintenta el mismo sin confirmar su offset",
			"particion", m.Particion, "offset", m.Offset, "intento", intento, "espera", espera.String(), "error", err)
		t := time.NewTimer(espera)
		select {
		case <-ctx.Done():
			t.Stop()
			return ctx.Err()
		case <-t.C:
		}
		espera = min(espera*2, k.o.EsperaMax)
	}
}

// Confirmar hace el commit síncrono del offset siguiente al mensaje (offset + 1) para su partición
func (k *Kafka) Confirmar(ctx context.Context, m procesador.Mensaje) error {
	return k.cl.CommitRecords(ctx, &kgo.Record{
		Topic:       m.Topico,
		Partition:   m.Particion,
		Offset:      m.Offset,
		LeaderEpoch: m.Epoca,
	})
}

// Publicar escribe un registro, con el traceparent en sus headers, y espera la confirmación del broker
// (acks=all)
func (k *Kafka) Publicar(ctx context.Context, topico string, clave, valor []byte) (procesador.Escrito, error) {
	registro := &kgo.Record{Topic: topico, Key: clave, Value: valor}
	ctx, span := IniciarEnvio(ctx, registro)
	r, err := k.cl.ProduceSync(ctx, registro).First()
	Terminar(span, err)
	if err != nil {
		return procesador.Escrito{}, err
	}
	return procesador.Escrito{Particion: r.Partition, Offset: r.Offset}, nil
}

// Cerrar sale del grupo y cierra las conexiones. No hace commit: lo pendiente se reentrega
func (k *Kafka) Cerrar() {
	k.cl.CloseAllowingRebalance()
}

// Estado describe el consumidor para /estado
func (k *Kafka) Estado() map[string]any {
	k.mu.Lock()
	asignacion := make(map[string][]int32, len(k.asignacion))
	for t, ps := range k.asignacion {
		asignacion[t] = append([]int32(nil), ps...)
	}
	k.mu.Unlock()
	e := map[string]any{"grupo": k.o.Grupo, "topico": k.o.Topico, "particiones": asignacion,
		"reintentos": k.reintentos.Load()}
	if u := k.ultimoError.Load(); u != nil {
		e["ultimoError"] = *u
	}
	return e
}

func (k *Kafka) anotarError(err error) {
	if err == nil || errors.Is(err, context.Canceled) {
		return
	}
	s := err.Error()
	k.ultimoError.Store(&s)
}

func (k *Kafka) alAsignar(_ context.Context, _ *kgo.Client, asignadas map[string][]int32) {
	k.mu.Lock()
	for t, ps := range asignadas {
		k.asignacion[t] = append(k.asignacion[t], ps...)
	}
	k.mu.Unlock()
	k.log.Info("particiones asignadas", "grupo", k.o.Grupo, "particiones", asignadas)
}

func (k *Kafka) alQuitar(motivo string) func(context.Context, *kgo.Client, map[string][]int32) {
	return func(_ context.Context, _ *kgo.Client, quitadas map[string][]int32) {
		k.mu.Lock()
		for t, ps := range quitadas {
			k.asignacion[t] = sinParticiones(k.asignacion[t], ps)
			if len(k.asignacion[t]) == 0 {
				delete(k.asignacion, t)
			}
		}
		k.mu.Unlock()
		if len(quitadas) > 0 {
			k.log.Info("particiones "+motivo, "grupo", k.o.Grupo, "particiones", quitadas)
		}
	}
}

func sinParticiones(actuales, quitar []int32) []int32 {
	r := actuales[:0]
	for _, p := range actuales {
		quitada := false
		for _, q := range quitar {
			if p == q {
				quitada = true
				break
			}
		}
		if !quitada {
			r = append(r, p)
		}
	}
	return r
}

// registroKafka pasa los mensajes de franz-go a slog, desde advertencias hacia arriba
type registroKafka struct{ log *slog.Logger }

func (r registroKafka) Level() kgo.LogLevel { return kgo.LogLevelWarn }

func (r registroKafka) Log(nivel kgo.LogLevel, msg string, claves ...any) {
	switch nivel {
	case kgo.LogLevelError:
		r.log.Error(msg, claves...)
	case kgo.LogLevelWarn:
		r.log.Warn(msg, claves...)
	case kgo.LogLevelInfo:
		r.log.Info(msg, claves...)
	default:
		r.log.Debug(msg, claves...)
	}
}
