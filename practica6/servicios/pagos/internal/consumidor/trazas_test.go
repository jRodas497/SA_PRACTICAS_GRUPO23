package consumidor

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"testing"

	"github.com/twmb/franz-go/pkg/kgo"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/propagation"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
	"go.opentelemetry.io/otel/trace"

	"ticketera/pagos/internal/procesador"
)

const (
	trazaRemota = "0af7651916cd43dd8448eb211c80319c"
	spanRemoto  = "b7ad6b7169203331"
)

func enMemoria(t *testing.T) *tracetest.SpanRecorder {
	t.Helper()
	spans := tracetest.NewSpanRecorder()
	otel.SetTracerProvider(sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(spans)))
	otel.SetTextMapPropagator(propagation.TraceContext{})
	return spans
}

type procesadorFalso func(ctx context.Context) error

func (f procesadorFalso) Procesar(ctx context.Context, _ procesador.Mensaje) error { return f(ctx) }

func consumir(t *testing.T, r *kgo.Record, f procesadorFalso) {
	t.Helper()
	o := Opciones{Grupo: "pagos", EsperaMin: 1, EsperaMax: 1}
	k := &Kafka{o: o, log: slog.New(slog.NewTextHandler(io.Discard, nil))}
	if err := k.procesar(context.Background(), f, r); err != nil {
		t.Fatal(err)
	}
}

// El header que deja Órdenes es el padre: el cobro sigue en la traza de la compra
func TestElConsumoContinuaLaTrazaDelHeader(t *testing.T) {
	spans := enMemoria(t)
	r := &kgo.Record{Topic: "ordenes.creadas", Headers: []kgo.RecordHeader{
		{Key: "traceparent", Value: []byte("00-" + trazaRemota + "-" + spanRemoto + "-01")}}}
	var dentro trace.SpanContext
	consumir(t, r, func(ctx context.Context) error {
		dentro = trace.SpanContextFromContext(ctx)
		return nil
	})
	fin := spans.Ended()
	if len(fin) != 1 {
		t.Fatalf("spans = %d, se esperaba 1", len(fin))
	}
	s := fin[0]
	if s.SpanContext().TraceID().String() != trazaRemota || dentro.TraceID().String() != trazaRemota {
		t.Errorf("trace_id = %s, se esperaba el del header", s.SpanContext().TraceID())
	}
	if s.Parent().SpanID().String() != spanRemoto || !s.Parent().IsRemote() {
		t.Errorf("padre = %v, se esperaba el span remoto %s", s.Parent(), spanRemoto)
	}
	if s.SpanKind() != trace.SpanKindConsumer || s.Name() != "process ordenes.creadas" {
		t.Errorf("span = %s %q", s.SpanKind(), s.Name())
	}
}

// Un productor que decidió no muestrear manda la marca 00: Pagos la respeta y no exporta nada
func TestRespetaLaDecisionDeMuestreoDelProductor(t *testing.T) {
	spans := enMemoria(t)
	r := &kgo.Record{Topic: "ordenes.creadas", Headers: []kgo.RecordHeader{
		{Key: "traceparent", Value: []byte("00-" + trazaRemota + "-" + spanRemoto + "-00")}}}
	consumir(t, r, func(ctx context.Context) error {
		if id := trace.SpanContextFromContext(ctx).TraceID().String(); id != trazaRemota {
			t.Errorf("trace_id = %s: aun sin muestrear, los logs necesitan el de la compra", id)
		}
		return nil
	})
	if n := len(spans.Ended()); n != 0 {
		t.Errorf("spans exportables = %d, se esperaba 0", n)
	}
}

func TestSinHeaderEmpiezaUnaTrazaNueva(t *testing.T) {
	spans := enMemoria(t)
	consumir(t, &kgo.Record{Topic: "ordenes.creadas"}, func(context.Context) error { return nil })
	if s := spans.Ended()[0]; !s.SpanContext().IsValid() || s.Parent().IsValid() {
		t.Errorf("se esperaba una raíz válida: %v, padre %v", s.SpanContext(), s.Parent())
	}
}

// Los reintentos son spans hermanos de la misma traza, y el fallido queda marcado con error
func TestCadaIntentoTieneSuSpan(t *testing.T) {
	spans := enMemoria(t)
	r := &kgo.Record{Topic: "ordenes.creadas", Headers: []kgo.RecordHeader{
		{Key: "traceparent", Value: []byte("00-" + trazaRemota + "-" + spanRemoto + "-01")}}}
	llamadas := 0
	consumir(t, r, func(context.Context) error {
		if llamadas++; llamadas == 1 {
			return errors.New("Redis caído")
		}
		return nil
	})
	fin := spans.Ended()
	if len(fin) != 2 {
		t.Fatalf("spans = %d, se esperaban 2", len(fin))
	}
	if fin[0].Status().Code != codes.Error || fin[1].Status().Code == codes.Error {
		t.Errorf("estados = %v y %v", fin[0].Status(), fin[1].Status())
	}
	for _, s := range fin {
		if s.SpanContext().TraceID().String() != trazaRemota || s.Parent().SpanID().String() != spanRemoto {
			t.Errorf("el intento quedó fuera de la traza: %v", s.SpanContext())
		}
	}
}

func TestElEnvioInyectaElSpanProductor(t *testing.T) {
	enMemoria(t)
	r := &kgo.Record{Topic: "pagos.procesados", Headers: []kgo.RecordHeader{{Key: "traceparent", Value: []byte("viejo")}}}
	_, span := IniciarEnvio(context.Background(), r)
	Terminar(span, nil)
	s := span.SpanContext()
	esperado := "00-" + s.TraceID().String() + "-" + s.SpanID().String() + "-01"
	if len(r.Headers) != 1 || string(r.Headers[0].Value) != esperado {
		t.Errorf("headers = %v, se esperaba un solo traceparent %s", r.Headers, esperado)
	}
}
