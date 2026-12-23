package registro

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func servidor(t *testing.T, h http.HandlerFunc) *Cliente {
	t.Helper()
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	return Nuevo(srv.URL+"/apis/ccompat/v7/", 2*time.Second)
}

func TestEsquemaPorID(t *testing.T) {
	c := servidor(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path != "/apis/ccompat/v7/schemas/ids/7" {
			t.Errorf("pedido inesperado %s %s", r.Method, r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"schema":"{\"type\":\"string\"}"}`))
	})
	s, err := c.EsquemaPorID(context.Background(), 7)
	if err != nil || s != `{"type":"string"}` {
		t.Errorf("EsquemaPorID = %q %v", s, err)
	}
}

func TestIDDeEsquemaNoRegistra(t *testing.T) {
	c := servidor(t, func(w http.ResponseWriter, r *http.Request) {
		// POST /subjects/{subject} busca; registrar sería POST /subjects/{subject}/versions
		if r.Method != http.MethodPost || r.URL.Path != "/apis/ccompat/v7/subjects/pagos.procesados-value" {
			t.Errorf("pedido inesperado %s %s", r.Method, r.URL.Path)
		}
		if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/vnd.schemaregistry.v1+json") {
			t.Errorf("Content-Type = %q", r.Header.Get("Content-Type"))
		}
		var cuerpo map[string]string
		if err := json.NewDecoder(r.Body).Decode(&cuerpo); err != nil || cuerpo["schema"] != "S" {
			t.Errorf("cuerpo = %v %v", cuerpo, err)
		}
		_, _ = w.Write([]byte(`{"subject":"pagos.procesados-value","version":1,"id":21,"schema":"S"}`))
	})
	id, err := c.IDDeEsquema(context.Background(), "pagos.procesados-value", "S")
	if err != nil || id != 21 {
		t.Errorf("IDDeEsquema = %d %v", id, err)
	}
}

func TestNoEncontrado(t *testing.T) {
	c := servidor(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte(`{"error_code":40403,"message":"Schema not found"}`))
	})
	_, err := c.EsquemaPorID(context.Background(), 999)
	if !errors.Is(err, ErrNoEncontrado) || !strings.Contains(err.Error(), "40403 Schema not found") {
		t.Errorf("EsquemaPorID = %v", err)
	}
}

func TestErrorDelServidorNoEsNoEncontrado(t *testing.T) {
	c := servidor(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	})
	_, err := c.EsquemaPorID(context.Background(), 1)
	if err == nil || errors.Is(err, ErrNoEncontrado) || !strings.Contains(err.Error(), "503") {
		t.Errorf("un 503 es transitorio, no ErrNoEncontrado: %v", err)
	}
}
