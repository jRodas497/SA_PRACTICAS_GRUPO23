// Package pasarela simula la pasarela de pagos. No mueve dinero ni recibe datos de tarjeta: decide el
// resultado con reglas fijas para poder demostrar cada caso.
//
//   - Monto mayor que MontoMaximo: RECHAZADO (rechazo de negocio, terminal; no se reintenta).
//   - idempotencyKey que empieza con PrefijoFalla: falla técnica (ErrFalla), que el consumidor reintenta.
//     Si después del prefijo viene un dígito n del 1 al 9, falla solo los primeros n intentos
//     (falla-cobro-2-… falla dos veces y aprueba al tercero); si no, falla siempre y la orden termina en la DLQ.
//   - En cualquier otro caso: APROBADO.
//
// En el consumidor, el cobro y su registro en el ledger son la misma transacción: si el proceso cae antes de
// confirmarla, el cobro simulado no ocurrió. Con una pasarela real no es así; ver practica3/docs/consumidor-idempotente.md
package pasarela

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"ticketera/pagos/internal/eventos"
)

// ErrFalla es una falla técnica del cobro: el consumidor la reintenta y al tercer intento envía la orden a
// la DLQ
var ErrFalla = errors.New("falla técnica del cobro simulado")

// Simulada es la pasarela simulada
type Simulada struct {
	MontoMaximo  int64         // por encima, RECHAZADO; 0 desactiva la regla
	PrefijoFalla string        // vacío desactiva las fallas programadas
	Demora       time.Duration // espera de cada cobro, para observar un reinicio a mitad del procesamiento
}

// Cobrar devuelve el estado (APROBADO o RECHAZADO) y el motivo de un rechazo, o ErrFalla
func (s Simulada) Cobrar(ctx context.Context, o eventos.OrdenCreada, intento int) (string, *string, error) {
	if s.Demora > 0 {
		t := time.NewTimer(s.Demora)
		defer t.Stop()
		select {
		case <-ctx.Done():
			return "", nil, ctx.Err()
		case <-t.C:
		}
	}
	if fallas, ok := s.fallasProgramadas(o.IdempotencyKey); ok && (fallas == 0 || intento <= fallas) {
		return "", nil, fmt.Errorf("%w (intento %d, clave con el prefijo de prueba %q)", ErrFalla, intento, s.PrefijoFalla)
	}
	if s.MontoMaximo > 0 && o.Monto > s.MontoMaximo {
		motivo := fmt.Sprintf("el monto %d supera el máximo de %d de la pasarela simulada", o.Monto, s.MontoMaximo)
		return eventos.PagoRechazado, &motivo, nil
	}
	return eventos.PagoAprobado, nil, nil
}

// fallasProgramadas dice si la clave tiene fallas programadas y cuántas: 0 significa que falla siempre
func (s Simulada) fallasProgramadas(clave string) (int, bool) {
	if s.PrefijoFalla == "" || !strings.HasPrefix(clave, s.PrefijoFalla) {
		return 0, false
	}
	resto := clave[len(s.PrefijoFalla):]
	if resto != "" && resto[0] >= '1' && resto[0] <= '9' {
		return int(resto[0] - '0'), true
	}
	return 0, true
}
