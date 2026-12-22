package procesador

import (
	"context"
	"errors"
	"slices"
	"testing"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/codes"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
)

type observadorFalso struct{ codigos, pagos []string }

func (o *observadorFalso) Peticion(codigo string, _ time.Duration) {
	o.codigos = append(o.codigos, codigo)
}
func (o *observadorFalso) Pago(estado string) { o.pagos = append(o.pagos, estado) }

func observado(t *testing.T) (*entorno, *observadorFalso, *tracetest.SpanRecorder) {
	t.Helper()
	spans := tracetest.NewSpanRecorder()
	otel.SetTracerProvider(sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(spans)))
	e, o := nuevoEntorno(t), &observadorFalso{}
	e.proc.d.Observador = o
	return e, o, spans
}

func TestCodigosPorResultado(t *testing.T) {
	e, o, _ := observado(t)
	aprobada := e.mensaje(orden("observada-0001", 100))
	e.debeProcesar(aprobada)
	e.debeProcesar(reentregar(aprobada))
	e.debeProcesar(e.mensaje(orden("observada-0002", 2_000_000))) // supera el máximo: rechazada
	e.debeProcesar(e.crudo([]byte("x"), []byte("{}")))            // ilegible
	e.debeProcesar(e.mensaje(orden("observada-0001", 999)))       // misma clave, otros datos
	e.debeProcesar(e.mensaje(orden("falla-cobro-0001", 100)))     // agota los intentos
	e.redis.caido = errors.New("Redis caído")
	e.debeFallar(e.mensaje(orden("observada-0003", 100)), nil)

	esperados := []string{CodigoOK, CodigoOK, CodigoOK, CodigoInvalido, CodigoConflicto, CodigoCobro, CodigoDependencia}
	if !slices.Equal(o.codigos, esperados) {
		t.Errorf("códigos = %v, se esperaba %v", o.codigos, esperados)
	}
	// La repetida no cuenta como un segundo pago
	if !slices.Equal(o.pagos, []string{"APROBADO", "RECHAZADO"}) {
		t.Errorf("pagos = %v", o.pagos)
	}
}

func TestElApagadoNoCuentaComoError(t *testing.T) {
	e, o, _ := observado(t)
	ctx, cancelar := context.WithCancel(context.Background())
	e.cob.alCobrar = func(int) { cancelar() }
	_ = e.proc.Procesar(ctx, e.mensaje(orden("falla-cobro-0002", 100)))
	if len(o.codigos) != 0 {
		t.Errorf("códigos = %v, se esperaba ninguno", o.codigos)
	}
}

func TestSpanManualDelCobro(t *testing.T) {
	e, _, spans := observado(t)
	e.debeProcesar(e.mensaje(orden("observada-0004", 100)))
	e.debeProcesar(e.mensaje(orden("falla-cobro-0003", 100)))
	fin := spans.Ended()
	if len(fin) != 2 || fin[0].Name() != "cobrar orden" {
		t.Fatalf("spans = %v", fin)
	}
	if fin[0].Status().Code == codes.Error || fin[1].Status().Code != codes.Error {
		t.Errorf("estados = %v y %v", fin[0].Status(), fin[1].Status())
	}
	if n := len(fin[1].Events()); n != MaxIntentosCobro {
		t.Errorf("eventos = %d, se esperaba uno por intento fallido", n)
	}
}
