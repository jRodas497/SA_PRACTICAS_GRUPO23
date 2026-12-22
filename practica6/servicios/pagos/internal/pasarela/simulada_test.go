package pasarela

import (
	"context"
	"errors"
	"testing"
	"time"

	"ticketera/pagos/internal/eventos"
)

func orden(clave string, monto int64) eventos.OrdenCreada {
	return eventos.OrdenCreada{IdempotencyKey: clave, Monto: monto, Moneda: "GTQ"}
}

func TestApruebaPorDefecto(t *testing.T) {
	s := Simulada{MontoMaximo: 1000, PrefijoFalla: "falla-cobro-"}
	estado, motivo, err := s.Cobrar(context.Background(), orden("clave-normal-01", 1000), 1)
	if err != nil || estado != eventos.PagoAprobado || motivo != nil {
		t.Errorf("Cobrar = %q %v %v", estado, motivo, err)
	}
}

func TestRechazaSobreElMaximo(t *testing.T) {
	s := Simulada{MontoMaximo: 1000}
	estado, motivo, err := s.Cobrar(context.Background(), orden("clave-normal-01", 1001), 1)
	if err != nil || estado != eventos.PagoRechazado || motivo == nil || *motivo == "" {
		t.Errorf("Cobrar = %q %v %v", estado, motivo, err)
	}
}

func TestFallaSiempreConElPrefijo(t *testing.T) {
	s := Simulada{PrefijoFalla: "falla-cobro-"}
	for intento := 1; intento <= 5; intento++ {
		if _, _, err := s.Cobrar(context.Background(), orden("falla-cobro-siempre", 10), intento); !errors.Is(err, ErrFalla) {
			t.Fatalf("intento %d: se esperaba ErrFalla, se obtuvo %v", intento, err)
		}
	}
}

func TestFallaLosPrimerosNIntentos(t *testing.T) {
	s := Simulada{PrefijoFalla: "falla-cobro-"}
	clave := "falla-cobro-2-abc"
	for intento := 1; intento <= 2; intento++ {
		if _, _, err := s.Cobrar(context.Background(), orden(clave, 10), intento); !errors.Is(err, ErrFalla) {
			t.Fatalf("intento %d debía fallar: %v", intento, err)
		}
	}
	if estado, _, err := s.Cobrar(context.Background(), orden(clave, 10), 3); err != nil || estado != eventos.PagoAprobado {
		t.Errorf("el tercer intento debía aprobar: %q %v", estado, err)
	}
}

func TestPrefijoVacioDesactivaLasFallas(t *testing.T) {
	s := Simulada{}
	if _, _, err := s.Cobrar(context.Background(), orden("falla-cobro-siempre", 10), 1); err != nil {
		t.Errorf("sin prefijo no debe fallar: %v", err)
	}
}

func TestDemoraRespetaLaCancelacion(t *testing.T) {
	s := Simulada{Demora: time.Hour}
	ctx, cancelar := context.WithCancel(context.Background())
	cancelar()
	if _, _, err := s.Cobrar(ctx, orden("clave-normal-01", 10), 1); !errors.Is(err, context.Canceled) {
		t.Errorf("se esperaba context.Canceled, se obtuvo %v", err)
	}
}
