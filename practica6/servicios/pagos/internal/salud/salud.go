// Package salud expone el estado del consumidor por HTTP en HEALTH_PORT (8081):
//
//   - GET /healthz      200 cuando terminó de arrancar; 503 antes. Es la ruta de las tres sondas del
//     Deployment (startupProbe, readinessProbe y livenessProbe). La livenessProbe
//     no corre hasta que pasa la startupProbe, y una vez listo el consumidor no vuelve a 503.
//   - GET /salud/vivo   200 mientras el proceso responde.
//   - GET /salud/listo  igual que /healthz.
//   - GET /estado       JSON con contadores, particiones asignadas, último error y failpoint.
//   - GET /cobros...    consultas de solo lectura del registro de cobros (ver ConsultasCobros).
//   - GET /metrics      métricas de Prometheus (ver Metricas).
package salud

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"strconv"
	"sync/atomic"
	"time"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/ledger"
)

// Servidor es el servidor HTTP de salud
type Servidor struct {
	srv   *http.Server
	mux   *http.ServeMux
	listo atomic.Bool
}

// Nuevo crea el servidor; estado arma el JSON de /estado en cada llamada
func Nuevo(puerto int, estado func() any) *Servidor {
	mux := http.NewServeMux()
	s := &Servidor{mux: mux}
	mux.HandleFunc("GET /salud/vivo", func(w http.ResponseWriter, _ *http.Request) {
		responder(w, http.StatusOK, map[string]string{"estado": "vivo"})
	})
	listo := func(w http.ResponseWriter, _ *http.Request) {
		if s.listo.Load() {
			responder(w, http.StatusOK, map[string]string{"estado": "listo"})
			return
		}
		responder(w, http.StatusServiceUnavailable, map[string]string{"estado": "iniciando"})
	}
	mux.HandleFunc("GET /healthz", listo)
	mux.HandleFunc("GET /salud/listo", listo)
	mux.HandleFunc("GET /estado", func(w http.ResponseWriter, _ *http.Request) {
		responder(w, http.StatusOK, estado())
	})
	s.srv = &http.Server{Addr: fmt.Sprintf(":%d", puerto), Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	return s
}

// Metricas agrega GET /metrics
func (s *Servidor) Metricas(h http.Handler) { s.mux.Handle("GET /metrics", h) }

// Cobros son las consultas de solo lectura del registro de cobros (las implementa *ledger.Ledger)
type Cobros interface {
	Consultar(ctx context.Context, clave, ordenID string) (ledger.Situacion, error)
	ContarCobros(ctx context.Context, clave, ordenID string) (int, error)
	Failpoints(ctx context.Context, clave string) ([]ledger.FailpointActivado, error)
	Resumir(ctx context.Context) (ledger.Resumen, error)
	Listar(ctx context.Context, limite int) ([]ledger.Cobro, error)
}

// ConsultasCobros agrega las rutas de consulta del registro; las usa la herramienta cobros dentro del pod:
//
//   - GET /cobros/resumen
//   - GET /cobros/orden?clave=CLAVE  o  ?ordenId=ORDEN_ID
//   - GET /cobros?limite=N
//
// Se registra antes de MarcarListo, cuando el registro ya está abierto
func (s *Servidor) ConsultasCobros(c Cobros) {
	s.mux.HandleFunc("GET /cobros/resumen", func(w http.ResponseWriter, r *http.Request) {
		res, err := c.Resumir(r.Context())
		responderConError(w, res, err)
	})
	s.mux.HandleFunc("GET /cobros/orden", func(w http.ResponseWriter, r *http.Request) {
		clave, ordenID := r.URL.Query().Get("clave"), r.URL.Query().Get("ordenId")
		if (clave == "") == (ordenID == "") {
			responder(w, http.StatusBadRequest, map[string]string{"error": "use clave u ordenId, solo uno"})
			return
		}
		res, err := ConsultarOrden(r.Context(), c, clave, ordenID)
		responderConError(w, res, err)
	})
	s.mux.HandleFunc("GET /cobros", func(w http.ResponseWriter, r *http.Request) {
		limite, err := strconv.Atoi(r.URL.Query().Get("limite"))
		if err != nil || limite < 1 || limite > 1000 {
			limite = 20
		}
		res, err := c.Listar(r.Context(), limite)
		responderConError(w, res, err)
	})
}

// Orden es la respuesta de /cobros/orden y de "cobros orden"
type Orden struct {
	OrdenID        string                     `json:"ordenId"`
	IdempotencyKey string                     `json:"idempotencyKey,omitempty"`
	Cobros         int                        `json:"cobros"`
	Conflicto      bool                       `json:"conflicto,omitempty"`
	Cobro          *ledger.Cobro              `json:"cobro"`
	Fallos         *ledger.Fallos             `json:"fallos"`
	Failpoints     []ledger.FailpointActivado `json:"failpoints"`
}

// ConsultarOrden arma lo que el registro sabe de una orden. Con la clave, el ordenId se calcula igual que
// en el productor
func ConsultarOrden(ctx context.Context, c Cobros, clave, ordenID string) (Orden, error) {
	r := Orden{OrdenID: ordenID, IdempotencyKey: clave, Failpoints: []ledger.FailpointActivado{}}
	if r.OrdenID == "" {
		r.OrdenID = eventos.OrdenIDPara(clave)
	}
	s, err := c.Consultar(ctx, r.IdempotencyKey, r.OrdenID)
	if errors.Is(err, ledger.ErrConflicto) {
		r.Conflicto = true // la clave y el ordenId llevan a cobros distintos; Cobros dice cuántos
	} else if err != nil {
		return r, err
	}
	if r.IdempotencyKey == "" && s.Cobro != nil {
		// Con solo el ordenId, los fallos se encuentran por la clave del cobro
		r.IdempotencyKey = s.Cobro.IdempotencyKey
		if s2, err := c.Consultar(ctx, r.IdempotencyKey, r.OrdenID); err == nil {
			s = s2
		}
	}
	r.Cobro, r.Fallos = s.Cobro, s.Fallos
	if r.Cobros, err = c.ContarCobros(ctx, r.IdempotencyKey, r.OrdenID); err != nil {
		return r, err
	}
	if r.IdempotencyKey != "" {
		if r.Failpoints, err = c.Failpoints(ctx, r.IdempotencyKey); err != nil {
			return r, err
		}
	}
	return r, nil
}

func responderConError(w http.ResponseWriter, v any, err error) {
	if err != nil {
		responder(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	responder(w, http.StatusOK, v)
}

// Handler devuelve el enrutador, para las pruebas
func (s *Servidor) Handler() http.Handler { return s.srv.Handler }

// MarcarListo hace que /healthz y /salud/listo respondan 200
func (s *Servidor) MarcarListo() { s.listo.Store(true) }

// Iniciar abre el puerto y atiende en segundo plano
func (s *Servidor) Iniciar(log *slog.Logger) error {
	ln, err := net.Listen("tcp", s.srv.Addr)
	if err != nil {
		return fmt.Errorf("abrir el puerto de salud %s: %w", s.srv.Addr, err)
	}
	go func() {
		if err := s.srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("el servidor de salud se detuvo", "error", err)
		}
	}()
	return nil
}

// Cerrar detiene el servidor
func (s *Servidor) Cerrar(ctx context.Context) error { return s.srv.Shutdown(ctx) }

func responder(w http.ResponseWriter, codigo int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(codigo)
	_ = json.NewEncoder(w).Encode(v)
}
