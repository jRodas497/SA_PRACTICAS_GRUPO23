// este package arma el servidor HTTP del servicio de reportes
package servidor

import (
	"encoding/json"
	"log/slog"
	"net/http"
	"time"
)

// Nuevo recibe la dirección de escucha y el logger, y devuelve el servidor HTTP con sus rutas
func Nuevo(direccion string, log *slog.Logger) *http.Server {
	mux := http.NewServeMux()

	// aquí solo se registra GET, así cualquier otro método devuelve 405 automáticamente
	mux.HandleFunc("GET /health", salud)

	return &http.Server{
		Addr:    direccion,
		Handler: registrarPeticiones(mux, log),
		// aquí se ponen límites para que una conexión lenta no se quede colgada para siempre
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
		ErrorLog:          slog.NewLogLogger(log.Handler(), slog.LevelError),
	}
}

// salud responde que el proceso está arriba. No consulta Keycloak ni Catálogo a propósito
func salud(w http.ResponseWriter, _ *http.Request) {
	EscribirJSON(w, http.StatusOK, map[string]string{"estado": "ok"})
}

// EscribirJSON serializa la respuesta como JSON con el status indicado
func EscribirJSON(w http.ResponseWriter, status int, cuerpo any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(cuerpo)
}

// EscribirError responde con el mismo formato de error que usa Catálogo: {"codigo","mensaje"}
func EscribirError(w http.ResponseWriter, status int, codigo, mensaje string) {
	EscribirJSON(w, status, map[string]string{"codigo": codigo, "mensaje": mensaje})
}

// grabadorStatus envuelve el ResponseWriter para poder saber qué status se respondió
type grabadorStatus struct {
	http.ResponseWriter
	status int
}

// WriteHeader guarda el status antes de mandarlo
func (g *grabadorStatus) WriteHeader(status int) {
	g.status = status
	g.ResponseWriter.WriteHeader(status)
}

// registrarPeticiones deja un log por cada petición con método, ruta, status y latencia
func registrarPeticiones(siguiente http.Handler, log *slog.Logger) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		inicio := time.Now()
		g := &grabadorStatus{ResponseWriter: w, status: http.StatusOK}
		siguiente.ServeHTTP(g, r)

		// el healthcheck de docker pega seguido, por eso mejor ponerlo en debug para no llenar los logs
		nivel := slog.LevelInfo
		if r.URL.Path == "/health" {
			nivel = slog.LevelDebug
		}
		// aquí no se registran headers para que el Authorization nunca termine en un log
		log.Log(r.Context(), nivel, "peticion atendida",
			"metodo", r.Method,
			"ruta", r.URL.Path,
			"status", g.status,
			"latencia_ms", time.Since(inicio).Milliseconds(),
		)
	})
}
