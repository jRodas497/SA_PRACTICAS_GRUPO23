package observabilidad

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"go.opentelemetry.io/otel/trace"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/procesador"
)

func TestLosLogsLlevanElContextoDeLaTraza(t *testing.T) {
	var salida bytes.Buffer
	log := NuevoRegistro(&salida, "pagos").With("ordenId", "o-1")
	sc := trace.NewSpanContext(trace.SpanContextConfig{TraceID: trace.TraceID{1}, SpanID: trace.SpanID{2}})
	log.WarnContext(trace.ContextWithSpanContext(context.Background(), sc), "cobro lento")
	log.Info("fuera de una traza")

	lineas := strings.Split(strings.TrimSpace(salida.String()), "\n")
	var con, sin map[string]any
	if err := json.Unmarshal([]byte(lineas[0]), &con); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal([]byte(lineas[1]), &sin); err != nil {
		t.Fatal(err)
	}
	for clave, valor := range map[string]string{"level": "WARN", "service": "pagos", "message": "cobro lento",
		"ordenId": "o-1", "trace_id": sc.TraceID().String(), "span_id": sc.SpanID().String()} {
		if con[clave] != valor {
			t.Errorf("%s = %v, se esperaba %q", clave, con[clave], valor)
		}
	}
	if _, hay := sin["trace_id"]; hay {
		t.Error("un log fuera de una traza no debe llevar trace_id")
	}
}

func TestMetricasExpuestas(t *testing.T) {
	m := NuevasMetricas("pagos")
	m.Peticion(procesador.CodigoOK, 30*time.Millisecond)
	m.Peticion(procesador.CodigoCobro, 2*time.Second)
	m.Pago(eventos.PagoRechazado)
	m.Exportacion(errors.New("connection refused"))

	w := httptest.NewRecorder()
	m.Handler().ServeHTTP(w, httptest.NewRequest("GET", "/metrics", nil))
	cuerpo, _ := io.ReadAll(w.Body)
	for _, linea := range []string{
		`ticketera_requests_total{code="OK",method="ProcesarOrden",service="pagos"} 1`,
		`ticketera_requests_total{code="UNAVAILABLE",method="ProcesarOrden",service="pagos"} 1`,
		`ticketera_requests_total{code="INTERNAL",method="ProcesarOrden",service="pagos"} 0`,
		`ticketera_request_duration_seconds_bucket{code="OK",method="ProcesarOrden",service="pagos",le="0.05"} 1`,
		`ticketera_request_duration_seconds_bucket{code="UNAVAILABLE",method="ProcesarOrden",service="pagos",le="1"} 0`,
		`ticketera_payments_approved_total{service="pagos"} 0`,
		`ticketera_payments_rejected_total{service="pagos"} 1`,
		`ticketera_trace_exports_total{result="error",service="pagos"} 1`,
	} {
		if !strings.Contains(string(cuerpo), linea+"\n") {
			t.Errorf("falta la serie %s", linea)
		}
	}
}
