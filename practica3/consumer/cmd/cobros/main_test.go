package main

import (
	"bytes"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestLeerPedido(t *testing.T) {
	validos := map[string][]string{
		"resumen": nil,
		"orden":   {"--clave", "dup-clave-0001"},
		"listar":  {"--limite", "5"},
	}
	for comando, args := range validos {
		if _, err := leerPedido(comando, args); err != nil {
			t.Errorf("%s %v: %v", comando, args, err)
		}
	}
	invalidos := []struct {
		comando string
		args    []string
	}{
		{"orden", nil},
		{"orden", []string{"--clave", "a", "--orden-id", "b"}},
		{"listar", []string{"--limite", "0"}},
		{"borrar", nil},
		{"resumen", []string{"de-mas"}},
	}
	for _, c := range invalidos {
		if _, err := leerPedido(c.comando, c.args); !errors.Is(err, errUso) {
			t.Errorf("%s %v debía ser uso inválido: %v", c.comando, c.args, err)
		}
	}
}

func TestPreguntaAlConsumidor(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/cobros/orden" || r.URL.Query().Get("clave") != "dup-clave-0001" {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write([]byte(`{"ordenId":"x","cobros":1}`))
	}))
	defer srv.Close()

	var salida, errores bytes.Buffer
	codigo := ejecutar([]string{"--url", srv.URL, "orden", "--clave", "dup-clave-0001"}, &salida, &errores)
	if codigo != 0 || !strings.Contains(salida.String(), `"cobros":1`) {
		t.Errorf("código %d, salida %q, errores %q", codigo, salida.String(), errores.String())
	}
	if codigo := ejecutar([]string{"--url", srv.URL, "listar"}, &salida, &errores); codigo != 1 {
		t.Errorf("una respuesta 404 debe dar código 1, dio %d", codigo)
	}
	if codigo := ejecutar(nil, &salida, &errores); codigo != 2 {
		t.Errorf("sin comando debe dar código 2, dio %d", codigo)
	}
}
