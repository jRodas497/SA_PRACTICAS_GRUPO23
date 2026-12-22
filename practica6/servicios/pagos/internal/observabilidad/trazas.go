package observabilidad

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracegrpc"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"google.golang.org/grpc"
	"google.golang.org/grpc/backoff"
)

// reconexion acota la espera entre intentos de conexión con el Collector. gRPC la hace crecer hasta 2 minutos por
// defecto: después de restaurar el Collector, las trazas seguirían perdiéndose todo ese tiempo
var reconexion = grpc.ConnectParams{
	Backoff:           backoff.Config{BaseDelay: time.Second, Multiplier: 1.6, Jitter: 0.2, MaxDelay: 5 * time.Second},
	MinConnectTimeout: 5 * time.Second,
}

// IniciarTrazas configura el SDK de OpenTelemetry con las variables estándar:
//
//   - OTEL_SERVICE_NAME: service.name; por defecto, servicio.
//   - OTEL_EXPORTER_OTLP_ENDPOINT: Collector, por OTLP/gRPC. Vacía, no se exporta nada, pero los spans se
//     crean igual y los logs conservan su trace_id.
//   - OTEL_TRACES_SAMPLER y OTEL_TRACES_SAMPLER_ARG: muestreo; las lee el SDK. Sin ellas usa
//     parentbased_always_on.
//
// Un Collector caído no detiene al servicio: el exportador falla en segundo plano, cada falla queda en el log
// y alExportar la cuenta. La función devuelta envía los spans pendientes y cierra el SDK
func IniciarTrazas(ctx context.Context, servicio string, log *slog.Logger,
	alExportar func(error)) (func(context.Context) error, error) {
	// Los atributos del entorno van al final para que OTEL_SERVICE_NAME tenga prioridad
	recurso, err := resource.New(ctx,
		resource.WithAttributes(attribute.String("service.name", servicio)),
		resource.WithTelemetrySDK(),
		resource.WithFromEnv())
	if err != nil {
		return nil, fmt.Errorf("describir el servicio para OpenTelemetry: %w", err)
	}
	destino := os.Getenv("OTEL_EXPORTER_OTLP_ENDPOINT")
	otel.SetErrorHandler(otel.ErrorHandlerFunc(func(err error) {
		log.Error("OpenTelemetry no pudo exportar las trazas", "endpoint", destino, "error", err)
	}))
	otel.SetTextMapPropagator(propagation.TraceContext{})

	opciones := []sdktrace.TracerProviderOption{sdktrace.WithResource(recurso)}
	if destino == "" {
		log.Warn("OTEL_EXPORTER_OTLP_ENDPOINT está vacía: las trazas no se exportan")
	} else {
		// No se conecta todavía: lee el destino del entorno
		exportador, err := otlptracegrpc.New(ctx, otlptracegrpc.WithDialOption(grpc.WithConnectParams(reconexion)))
		if err != nil {
			return nil, fmt.Errorf("crear el exportador OTLP: %w", err)
		}
		opciones = append(opciones, sdktrace.WithBatcher(exportadorContado{exportador, alExportar}))
		log.Info("trazas por OTLP/gRPC", "endpoint", destino)
	}
	proveedor := sdktrace.NewTracerProvider(opciones...)
	otel.SetTracerProvider(proveedor)
	return proveedor.Shutdown, nil
}

// exportadorContado avisa el resultado de cada lote enviado al Collector
type exportadorContado struct {
	sdktrace.SpanExporter
	aviso func(error)
}

func (e exportadorContado) ExportSpans(ctx context.Context, spans []sdktrace.ReadOnlySpan) error {
	err := e.SpanExporter.ExportSpans(ctx, spans)
	if e.aviso != nil {
		e.aviso(err)
	}
	return err
}
