package consumidor

import (
	"context"
	"strconv"

	"github.com/twmb/franz-go/pkg/kgo"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/trace"
)

// trazador se pide en cada uso para tomar el proveedor vigente (en las pruebas, uno en memoria)
func trazador() trace.Tracer { return otel.Tracer("ticketera/pagos/consumidor") }

// cabeceras adapta los headers de un registro de Kafka a la interfaz de propagación de OpenTelemetry
type cabeceras struct{ r *kgo.Record }

func (c cabeceras) Get(clave string) string {
	for _, h := range c.r.Headers {
		if h.Key == clave {
			return string(h.Value)
		}
	}
	return ""
}

func (c cabeceras) Set(clave, valor string) {
	for i := range c.r.Headers {
		if c.r.Headers[i].Key == clave {
			c.r.Headers[i].Value = []byte(valor)
			return
		}
	}
	c.r.Headers = append(c.r.Headers, kgo.RecordHeader{Key: clave, Value: []byte(valor)})
}

func (c cabeceras) Keys() []string {
	claves := make([]string, 0, len(c.r.Headers))
	for _, h := range c.r.Headers {
		claves = append(claves, h.Key)
	}
	return claves
}

// iniciarProceso abre el span CONSUMER de un intento. El traceparent del header es su padre remoto, así que
// el cobro queda en la misma traza que la compra. Sin ese header (un productor sin instrumentar) no hay de
// dónde continuar: empieza una traza nueva
func iniciarProceso(ctx context.Context, r *kgo.Record, grupo string, intento int) (context.Context, trace.Span) {
	ctx = otel.GetTextMapPropagator().Extract(ctx, cabeceras{r})
	return trazador().Start(ctx, "process "+r.Topic, trace.WithSpanKind(trace.SpanKindConsumer),
		trace.WithAttributes(
			attribute.String("messaging.system", "kafka"),
			attribute.String("messaging.operation.name", "process"),
			attribute.String("messaging.operation.type", "process"),
			attribute.String("messaging.destination.name", r.Topic),
			attribute.String("messaging.destination.partition.id", strconv.Itoa(int(r.Partition))),
			attribute.String("messaging.consumer.group.name", grupo),
			attribute.String("messaging.kafka.message.key", string(r.Key)),
			attribute.Int64("messaging.kafka.offset", r.Offset),
			attribute.Int("ticketera.intento", intento),
		))
}

// IniciarEnvio abre el span PRODUCER de un registro y escribe el traceparent en sus headers
func IniciarEnvio(ctx context.Context, r *kgo.Record) (context.Context, trace.Span) {
	ctx, span := trazador().Start(ctx, "send "+r.Topic, trace.WithSpanKind(trace.SpanKindProducer),
		trace.WithAttributes(
			attribute.String("messaging.system", "kafka"),
			attribute.String("messaging.operation.name", "send"),
			attribute.String("messaging.operation.type", "send"),
			attribute.String("messaging.destination.name", r.Topic),
			attribute.String("messaging.kafka.message.key", string(r.Key)),
		))
	otel.GetTextMapPropagator().Inject(ctx, cabeceras{r})
	return ctx, span
}

// Terminar cierra el span y lo marca con error si err no es nil
func Terminar(span trace.Span, err error) {
	if err != nil {
		span.RecordError(err)
		span.SetStatus(codes.Error, err.Error())
	}
	span.End()
}
