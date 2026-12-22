// Package observabilidad reúne las tres señales de Pagos: logs JSON con el contexto de traza, trazas con el
// SDK de OpenTelemetry y métricas de Prometheus. Los nombres son los de docs/contrato-integracion.md
package observabilidad

import (
	"context"
	"io"
	"log/slog"

	"go.opentelemetry.io/otel/trace"
)

// NuevoRegistro crea el logger del servicio: una línea JSON por evento con time, level, message y service.
// Lo que se registra con un contexto (InfoContext, WarnContext...) lleva además el trace_id y el span_id del
// span activo; lo que ocurre fuera de una traza, como el arranque, no los lleva
func NuevoRegistro(salida io.Writer, servicio string) *slog.Logger {
	base := slog.NewJSONHandler(salida, &slog.HandlerOptions{
		ReplaceAttr: func(grupos []string, a slog.Attr) slog.Attr {
			if len(grupos) == 0 && a.Key == slog.MessageKey {
				a.Key = "message"
			}
			return a
		},
	})
	return slog.New(conTraza{base}).With("service", servicio)
}

// conTraza agrega los ids del span activo a cada registro
type conTraza struct{ slog.Handler }

func (h conTraza) Handle(ctx context.Context, r slog.Record) error {
	if s := trace.SpanContextFromContext(ctx); s.IsValid() {
		r.AddAttrs(slog.String("trace_id", s.TraceID().String()), slog.String("span_id", s.SpanID().String()))
	}
	return h.Handler.Handle(ctx, r)
}

func (h conTraza) WithAttrs(attrs []slog.Attr) slog.Handler {
	return conTraza{h.Handler.WithAttrs(attrs)}
}

func (h conTraza) WithGroup(nombre string) slog.Handler {
	return conTraza{h.Handler.WithGroup(nombre)}
}
