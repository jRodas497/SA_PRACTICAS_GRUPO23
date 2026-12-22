package pasarela

import (
	"context"
	"fmt"
	"hash/fnv"
	"log/slog"
	"math"
	"time"

	"ticketera/pagos/internal/eventos"
)

// Cobrador es la pasarela que envuelve ConFallas
type Cobrador interface {
	Cobrar(ctx context.Context, o eventos.OrdenCreada, intento int) (string, *string, error)
}

// ConFallas agrega fallas controladas a una pasarela, para las demostraciones:
//
//   - Latencia: espera fija antes de cada cobro.
//   - TasaErrores: fracción de órdenes (0 a 1) cuyo cobro falla siempre; terminan en la DLQ. Se decide con un
//     hash del ordenId y no al azar: los reintentos de una orden dan el mismo resultado.
//
// Cada falla provocada queda en el log con el trace_id de la compra
type ConFallas struct {
	Cobrador
	Latencia    time.Duration
	TasaErrores float64
	Log         *slog.Logger
}

// Cobrar aplica las fallas y, si la orden no debe fallar, cobra con la pasarela envuelta
func (f ConFallas) Cobrar(ctx context.Context, o eventos.OrdenCreada, intento int) (string, *string, error) {
	if f.Latencia > 0 {
		f.Log.WarnContext(ctx, "latencia inyectada en la pasarela", "falla", "FALLA_LATENCIA",
			"latencia", f.Latencia.String(), "ordenId", o.OrdenID)
		t := time.NewTimer(f.Latencia)
		defer t.Stop()
		select {
		case <-ctx.Done():
			return "", nil, ctx.Err()
		case <-t.C:
		}
	}
	if fraccion(o.OrdenID) < f.TasaErrores {
		f.Log.WarnContext(ctx, "error inyectado en la pasarela", "falla", "FALLA_TASA_ERRORES",
			"tasa", f.TasaErrores, "ordenId", o.OrdenID)
		return "", nil, fmt.Errorf("%w (intento %d, provocada por FALLA_TASA_ERRORES)", ErrFalla, intento)
	}
	return f.Cobrador.Cobrar(ctx, o, intento)
}

// fraccion reparte los ids de forma uniforme en [0, 1)
func fraccion(id string) float64 {
	h := fnv.New32a()
	_, _ = h.Write([]byte(id))
	return float64(h.Sum32()) / (math.MaxUint32 + 1)
}
