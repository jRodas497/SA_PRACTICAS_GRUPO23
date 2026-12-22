package procesador

import (
	"context"
	"fmt"
	"log/slog"
	"sync/atomic"
)

// Punto es un lugar del procesamiento donde un failpoint de laboratorio puede detener al consumidor
type Punto string

// Puntos de falla, en el orden en que se recorren
const (
	// AntesDeCobro: la clave ya está reservada en Redis y el lease tomado, pero el cobro no ocurrió
	AntesDeCobro Punto = "antes-de-cobro"
	// DespuesDeCobro: el cobro está en el registro (publicado = 0); falta publicar PagoProcesado y el commit
	DespuesDeCobro Punto = "despues-de-cobro"
	// AntesDeCommit: todo terminó (PagoProcesado confirmado, Redis COMPLETADO) menos el commit del offset
	AntesDeCommit Punto = "antes-de-commit"
)

// RegistroFailpoints guarda qué failpoints ya se activaron; lo implementa el ledger, así la activación
// sobrevive al reinicio del pod
type RegistroFailpoints interface {
	FailpointDisparado(ctx context.Context, clave, punto string) (bool, error)
	RegistrarFailpoint(ctx context.Context, clave, punto string) error
}

// Failpoints es el failpoint de laboratorio configurado con PAGOS_FAILPOINT y PAGOS_FAILPOINT_CLAVE. Está
// deshabilitado por defecto (nil). Aplica a un solo punto y una sola clave, y se activa una sola vez: la
// primera vez que el procesamiento de esa clave llega al punto, lo registra en el ledger, escribe
// "FAILPOINT alcanzado" en el log y se queda detenido sin confirmar el offset hasta que el pod termina.
// La prueba de duplicados espera esa línea y reinicia el pod
type Failpoints struct {
	punto     Punto
	clave     string
	reg       RegistroFailpoints
	log       *slog.Logger
	accion    func(ctx context.Context) error
	alcanzado atomic.Bool
}

// NuevosFailpoints devuelve nil si punto está vacío
func NuevosFailpoints(punto Punto, clave string, reg RegistroFailpoints, log *slog.Logger) *Failpoints {
	if punto == "" {
		return nil
	}
	return &Failpoints{punto: punto, clave: clave, reg: reg, log: log, accion: detenerHastaCancelar}
}

// detenerHastaCancelar deja al consumidor detenido hasta que se cancela el contexto (SIGTERM) o el proceso
// muere (SIGKILL). Al volver devuelve el error del contexto, así no se hace el commit
func detenerHastaCancelar(ctx context.Context) error {
	<-ctx.Done()
	return ctx.Err()
}

// Alcanzar se llama al pasar por cada punto. Devuelve un error si el failpoint se activó; el procesamiento
// se abandona sin commit
func (f *Failpoints) Alcanzar(ctx context.Context, punto Punto, clave string) error {
	if f == nil || f.punto != punto || f.clave != clave {
		return nil
	}
	disparado, err := f.reg.FailpointDisparado(ctx, clave, string(punto))
	if err != nil {
		return fmt.Errorf("consultar el failpoint %s: %w", punto, err)
	}
	if disparado {
		return nil
	}
	if err := f.reg.RegistrarFailpoint(ctx, clave, string(punto)); err != nil {
		return fmt.Errorf("registrar el failpoint %s: %w", punto, err)
	}
	f.alcanzado.Store(true)
	f.log.WarnContext(ctx, "FAILPOINT alcanzado: el consumidor queda detenido sin confirmar el offset; reinicie el pod",
		"failpoint", string(punto), "idempotencyKey", clave)
	if err := f.accion(ctx); err != nil {
		return fmt.Errorf("failpoint %s: %w", punto, err)
	}
	return fmt.Errorf("failpoint %s: procesamiento abandonado", punto)
}

// Estado describe el failpoint para /estado
func (f *Failpoints) Estado() map[string]any {
	if f == nil {
		return map[string]any{"habilitado": false}
	}
	return map[string]any{"habilitado": true, "punto": string(f.punto), "idempotencyKey": f.clave,
		"alcanzado": f.alcanzado.Load()}
}
