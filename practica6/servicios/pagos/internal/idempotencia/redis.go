// Package idempotencia guarda en Redis la reserva de cada clave de idempotencia y el lease de quien la
// está procesando.
//
//   - pagos:idempotency:<clave>  SET NX EX 86400. Valor "ESTADO|ordenId|huella". Dice que la clave ya se vio,
//     con qué datos y hasta dónde llegó: EN_PROCESO, COMPLETADO o EN_DLQ. Dura 24 horas.
//   - pagos:lease:<clave>        SET NX PX. Valor: token del proceso dueño. Dura poco (LEASE_PROCESAMIENTO), así
//     una caída a mitad del procesamiento se recupera en segundos y no en 24 horas.
//
// Redis evita el trabajo repetido, pero no es la prueba del cobro: esa es el registro de cobros (paquete
// ledger). Si se borra una clave de Redis, el registro reconstruye la protección
package idempotencia

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/redis/go-redis/v9"
)

// TTLClave es la vigencia de la reserva de una clave, fijada por el enunciado
const TTLClave = 24 * time.Hour

const (
	prefijoClave = "pagos:idempotency:"
	prefijoLease = "pagos:lease:"
)

// Estado de una clave en Redis
type Estado string

// Estados posibles de la reserva
const (
	EnProceso  Estado = "EN_PROCESO"
	Completado Estado = "COMPLETADO"
	EnDLQ      Estado = "EN_DLQ"
)

// Valor es el contenido de pagos:idempotency:<clave>
type Valor struct {
	Estado  Estado
	OrdenID string
	Huella  string
}

// Texto es la forma en que el valor se guarda en Redis
func (v Valor) Texto() string { return string(v.Estado) + "|" + v.OrdenID + "|" + v.Huella }

// MismaOrden dice si dos valores son de la misma orden con los mismos datos, sin importar el estado
func (v Valor) MismaOrden(o Valor) bool { return v.OrdenID == o.OrdenID && v.Huella == o.Huella }

// ParsearValor lee un valor guardado
func ParsearValor(s string) (Valor, error) {
	partes := strings.SplitN(s, "|", 3)
	if len(partes) != 3 {
		return Valor{}, fmt.Errorf("se esperaba ESTADO|ordenId|huella y hay %q", s)
	}
	v := Valor{Estado: Estado(partes[0]), OrdenID: partes[1], Huella: partes[2]}
	switch v.Estado {
	case EnProceso, Completado, EnDLQ:
		return v, nil
	}
	return Valor{}, fmt.Errorf("estado desconocido %q", partes[0])
}

// ClaveRedis es el nombre de la reserva de una clave de idempotencia
func ClaveRedis(clave string) string { return prefijoClave + clave }

// ClaveLease es el nombre del lease de una clave de idempotencia
func ClaveLease(clave string) string { return prefijoLease + clave }

// Redis implementa la reserva y el lease. Cada operación que compara y cambia es un script Lua, que Redis
// ejecuta de forma atómica
type Redis struct {
	cl    *redis.Client
	lease time.Duration
}

// NuevoRedis usa el cliente dado; lease es la duración del lease de procesamiento
func NuevoRedis(cl *redis.Client, lease time.Duration) *Redis {
	return &Redis{cl: cl, lease: lease}
}

// Reservar ejecuta SET pagos:idempotency:<clave> <valor> NX EX 86400. Si la clave ya existía no la cambia y
// devuelve su valor actual
func (r *Redis) Reservar(ctx context.Context, clave string, v Valor) (bool, Valor, error) {
	k := ClaveRedis(clave)
	for range 3 {
		ok, err := r.cl.SetNX(ctx, k, v.Texto(), TTLClave).Result()
		if err != nil {
			return false, Valor{}, fmt.Errorf("SET %s NX EX %d: %w", k, int(TTLClave/time.Second), err)
		}
		if ok {
			return true, v, nil
		}
		actual, err := r.cl.Get(ctx, k).Result()
		if errors.Is(err, redis.Nil) {
			continue // venció o la borraron entre el SET y el GET: se intenta reservar otra vez
		}
		if err != nil {
			return false, Valor{}, fmt.Errorf("GET %s: %w", k, err)
		}
		val, err := ParsearValor(actual)
		if err != nil {
			return false, Valor{}, fmt.Errorf("valor inesperado en %s (se puede borrar: el registro de cobros manda): %w", k, err)
		}
		return false, val, nil
	}
	return false, Valor{}, fmt.Errorf("la clave %s cambió tres veces durante la reserva", k)
}

// scriptFinalizar cambia el estado si la clave guarda la misma orden (sufijo "ordenId|huella") conservando
// el TTL, o la vuelve a crear con 24 horas si ya no existe. Devuelve 0 si la clave tiene otra orden
var scriptFinalizar = redis.NewScript(`
local actual = redis.call('GET', KEYS[1])
if not actual then
  redis.call('SET', KEYS[1], ARGV[1], 'EX', ARGV[2])
  return 1
end
local sufijo = string.match(actual, '^[^|]*|(.*)$')
if sufijo == ARGV[3] then
  redis.call('SET', KEYS[1], ARGV[1], 'KEEPTTL')
  return 1
end
return 0
`)

// Finalizar deja la clave en su estado final (COMPLETADO o EN_DLQ)
func (r *Redis) Finalizar(ctx context.Context, clave string, v Valor) (bool, error) {
	n, err := scriptFinalizar.Run(ctx, r.cl, []string{ClaveRedis(clave)},
		v.Texto(), int(TTLClave/time.Second), v.OrdenID+"|"+v.Huella).Int()
	if err != nil {
		return false, fmt.Errorf("finalizar %s: %w", ClaveRedis(clave), err)
	}
	return n == 1, nil
}

// TomarLease ejecuta SET pagos:lease:<clave> <token> NX PX <lease>
func (r *Redis) TomarLease(ctx context.Context, clave, token string) (bool, error) {
	ok, err := r.cl.SetNX(ctx, ClaveLease(clave), token, r.lease).Result()
	if err != nil {
		return false, fmt.Errorf("tomar el lease %s: %w", ClaveLease(clave), err)
	}
	return ok, nil
}

// scriptRenovar alarga el lease si sigue siendo del token, o lo toma de nuevo si venció y nadie lo tomó
var scriptRenovar = redis.NewScript(`
local actual = redis.call('GET', KEYS[1])
if actual == ARGV[1] then
  return redis.call('PEXPIRE', KEYS[1], ARGV[2])
end
if not actual then
  redis.call('SET', KEYS[1], ARGV[1], 'PX', ARGV[2])
  return 1
end
return 0
`)

// RenovarLease alarga el lease antes de un paso largo. Devuelve false si otro proceso lo tiene
func (r *Redis) RenovarLease(ctx context.Context, clave, token string) (bool, error) {
	n, err := scriptRenovar.Run(ctx, r.cl, []string{ClaveLease(clave)}, token, r.lease.Milliseconds()).Int()
	if err != nil {
		return false, fmt.Errorf("renovar el lease %s: %w", ClaveLease(clave), err)
	}
	return n == 1, nil
}

// scriptSoltar borra el lease solo si es del token: un proceso viejo no puede borrar el lease de otro
var scriptSoltar = redis.NewScript(`
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
`)

// SoltarLease libera el lease del token
func (r *Redis) SoltarLease(ctx context.Context, clave, token string) error {
	if err := scriptSoltar.Run(ctx, r.cl, []string{ClaveLease(clave)}, token).Err(); err != nil {
		return fmt.Errorf("soltar el lease %s: %w", ClaveLease(clave), err)
	}
	return nil
}
