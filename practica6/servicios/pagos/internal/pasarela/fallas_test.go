package pasarela

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"testing"
	"time"

	"ticketera/pagos/internal/eventos"
)

func conFallas(latencia time.Duration, tasa float64) ConFallas {
	return ConFallas{Cobrador: Simulada{}, Latencia: latencia, TasaErrores: tasa,
		Log: slog.New(slog.NewTextHandler(io.Discard, nil))}
}

func ordenNumero(i int) eventos.OrdenCreada {
	return eventos.OrdenCreada{OrdenID: eventos.OrdenIDPara(fmt.Sprintf("prueba-%05d", i)), Monto: 100}
}

func TestTasaDeErrores(t *testing.T) {
	for _, tasa := range []float64{0, 0.2, 1} {
		fallas := 0
		for i := range 5000 {
			o := ordenNumero(i)
			_, _, err := conFallas(0, tasa).Cobrar(context.Background(), o, 1)
			_, _, otra := conFallas(0, tasa).Cobrar(context.Background(), o, 2)
			if errors.Is(err, ErrFalla) != errors.Is(otra, ErrFalla) {
				t.Fatal("los intentos de una misma orden deben dar el mismo resultado")
			}
			if err != nil {
				fallas++
			}
		}
		if real := float64(fallas) / 5000; real < tasa-0.03 || real > tasa+0.03 {
			t.Errorf("tasa %.1f: fallaron %.3f", tasa, real)
		}
	}
}

func TestLatencia(t *testing.T) {
	inicio := time.Now()
	estado, _, err := conFallas(40*time.Millisecond, 0).Cobrar(context.Background(), ordenNumero(1), 1)
	if err != nil || estado != eventos.PagoAprobado || time.Since(inicio) < 40*time.Millisecond {
		t.Errorf("estado %q, error %v, tardó %s", estado, err, time.Since(inicio))
	}
	ctx, cancelar := context.WithCancel(context.Background())
	cancelar()
	if _, _, err := conFallas(time.Hour, 0).Cobrar(ctx, ordenNumero(1), 1); !errors.Is(err, context.Canceled) {
		t.Errorf("error = %v, se esperaba la cancelación", err)
	}
}
