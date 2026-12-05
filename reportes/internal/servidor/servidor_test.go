package servidor

import (
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// TestSaludRespondeOK revisa que /health devuelva 200 con el JSON esperado
func TestSaludRespondeOK(t *testing.T) {
	srv := Nuevo("127.0.0.1:0", slog.New(slog.NewTextHandler(io.Discard, nil)), nil)
	rec := httptest.NewRecorder()
	srv.Handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/health", nil))

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("content-type = %q", ct)
	}
	if !strings.Contains(rec.Body.String(), `"estado":"ok"`) {
		t.Errorf("cuerpo = %s", rec.Body.String())
	}
}

// TestRutasYMetodosNoPermitidos revisa que otro método o ruta no se atiendan
func TestRutasYMetodosNoPermitidos(t *testing.T) {
	srv := Nuevo("127.0.0.1:0", slog.New(slog.NewTextHandler(io.Discard, nil)), nil)

	rec := httptest.NewRecorder()
	srv.Handler.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/health", nil))
	if rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("POST /health status = %d", rec.Code)
	}

	rec = httptest.NewRecorder()
	srv.Handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/no-existe", nil))
	if rec.Code != http.StatusNotFound {
		t.Errorf("GET /no-existe status = %d", rec.Code)
	}
}

// TestRutaDelReporte revisa que la ruta del reporte llegue al handler que se le pasa
func TestRutaDelReporte(t *testing.T) {
	llamado := false
	reporte := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		llamado = true
		w.WriteHeader(http.StatusOK)
	})
	srv := Nuevo("127.0.0.1:0", slog.New(slog.NewTextHandler(io.Discard, nil)), reporte)

	rec := httptest.NewRecorder()
	srv.Handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reportes/eventos-por-fecha", nil))
	if !llamado || rec.Code != http.StatusOK {
		t.Fatalf("llamado=%v status=%d", llamado, rec.Code)
	}

	rec = httptest.NewRecorder()
	srv.Handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reportes/eventos-por-fecha/", nil))
	if rec.Code != http.StatusNotFound {
		t.Errorf("con barra final status = %d", rec.Code)
	}
}
