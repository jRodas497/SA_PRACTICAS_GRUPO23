package reporte

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"ticketera/reportes/internal/catalogo"
	"ticketera/reportes/internal/resumen"
	"ticketera/reportes/internal/token"
)

// fuenteFalsa devuelve siempre los mismos eventos o el mismo error
type fuenteFalsa struct {
	eventos []resumen.Evento
	err     error
}

// ListarEventos devuelve lo configurado
func (f fuenteFalsa) ListarEventos(context.Context) ([]resumen.Evento, error) {
	return f.eventos, f.err
}

// ejecutar arma el handler con la fuente indicada y hace un GET
func ejecutar(t *testing.T, f fuenteFalsa) *httptest.ResponseRecorder {
	t.Helper()
	zona, _ := time.LoadLocation("America/Guatemala")
	h := Nuevo(f, zona, func() int64 { return 1 }, nil)
	h.ahora = func() time.Time { return time.Date(2026, 12, 4, 20, 0, 0, 0, time.UTC) }
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/reportes/eventos-por-fecha", nil))
	return rec
}

// TestReporteExitoso revisa que el endpoint arme el resumen cuando Catálogo responde bien
func TestReporteExitoso(t *testing.T) {
	rec := ejecutar(t, fuenteFalsa{eventos: []resumen.Evento{
		{ID: "a", Fecha: time.Date(2026, 12, 5, 0, 30, 0, 0, time.UTC), Estado: resumen.EstadoActivo},
		{ID: "b", Fecha: time.Date(2026, 12, 5, 18, 0, 0, 0, time.UTC), Estado: resumen.EstadoCancelado},
	}})

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, cuerpo = %s", rec.Code, rec.Body)
	}
	if rec.Header().Get("X-Solicitudes-Token") != "1" {
		t.Errorf("X-Solicitudes-Token = %q", rec.Header().Get("X-Solicitudes-Token"))
	}
	var r resumen.Resumen
	if err := json.Unmarshal(rec.Body.Bytes(), &r); err != nil {
		t.Fatal(err)
	}
	if r.TotalEventos != 2 || len(r.Resumen) != 2 || r.Resumen[0].Fecha != "2026-12-04" {
		t.Errorf("resumen = %+v", r)
	}
}

// TestTraduccionDeErrores revisa que cada falla se vea distinta y nunca como lista vacía
func TestTraduccionDeErrores(t *testing.T) {
	casos := []struct {
		nombre string
		err    error
		status int
		codigo string
		origen string
	}{
		{"secret malo", &token.ErrorToken{Status: 401, Codigo: "invalid_client"}, 502, "TOKEN_SERVICIO_RECHAZADO", "keycloak"},
		{"keycloak caido", &token.ErrorToken{Codigo: token.CodigoNoDisponible, Causa: errors.New("connection refused")}, 503, "IDENTIDAD_NO_DISPONIBLE", "keycloak"},
		{"keycloak lento", &token.ErrorToken{Codigo: token.CodigoNoDisponible, Causa: context.DeadlineExceeded}, 504, "DEADLINE_EXCEEDED", "keycloak"},
		{"audiencia", &catalogo.ErrorCatalogo{Status: 401, Codigo: catalogo.CodigoNoAutenticado, Mensaje: "The required audience is missing"}, 502, "CATALOGO_UNAUTHENTICATED", "catalogo"},
		{"sin rol", &catalogo.ErrorCatalogo{Status: 403, Codigo: catalogo.CodigoPermisoDenegado}, 502, "CATALOGO_PERMISSION_DENIED", "catalogo"},
		{"plazo", &catalogo.ErrorCatalogo{Status: 504, Codigo: catalogo.CodigoPlazoAgotado}, 504, "DEADLINE_EXCEEDED", "catalogo"},
		{"catalogo caido", &catalogo.ErrorCatalogo{Codigo: catalogo.CodigoNoDisponible}, 503, "CATALOGO_NO_DISPONIBLE", "catalogo"},
		{"bd caida", &catalogo.ErrorCatalogo{Status: 503, Codigo: "UNAVAILABLE"}, 503, "CATALOGO_NO_DISPONIBLE", "catalogo"},
		{"error interno catalogo", &catalogo.ErrorCatalogo{Status: 500, Codigo: "INTERNAL"}, 502, "ERROR_CATALOGO", "catalogo"},
		{"respuesta rota", &catalogo.ErrorCatalogo{Status: 200, Codigo: catalogo.CodigoRespuestaInvalida}, 502, "RESPUESTA_INVALIDA", "catalogo"},
		{"error raro", errors.New("algo"), 500, "INTERNAL", "reportes"},
	}
	for _, c := range casos {
		t.Run(c.nombre, func(t *testing.T) {
			rec := ejecutar(t, fuenteFalsa{err: c.err})
			var cuerpo respuestaError
			if err := json.Unmarshal(rec.Body.Bytes(), &cuerpo); err != nil {
				t.Fatal(err)
			}
			if rec.Code != c.status || cuerpo.Codigo != c.codigo || cuerpo.Origen != c.origen {
				t.Errorf("status=%d cuerpo=%+v", rec.Code, cuerpo)
			}
		})
	}
}

// TestDatoInvalidoEnResumen revisa que un estado desconocido salga como error y no como resumen
func TestDatoInvalidoEnResumen(t *testing.T) {
	rec := ejecutar(t, fuenteFalsa{eventos: []resumen.Evento{
		{ID: "x", Fecha: time.Now(), Estado: "OTRO"},
	}})
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("status = %d", rec.Code)
	}
	if !json.Valid(rec.Body.Bytes()) {
		t.Errorf("cuerpo no es JSON: %s", rec.Body)
	}
}
