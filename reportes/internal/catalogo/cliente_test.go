package catalogo

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"testing"
	"time"

	"ticketera/reportes/internal/resumen"
)

// tokensFalsos simula el proveedor de token: entrega tokens numerados y registra invalidaciones
type tokensFalsos struct {
	mu           sync.Mutex
	actual       int
	invalidados  []string
	errorDeToken error
}

// Token devuelve el token actual o el error configurado
func (f *tokensFalsos) Token(context.Context) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.errorDeToken != nil {
		return "", f.errorDeToken
	}
	return fmt.Sprintf("token-%d", f.actual), nil
}

// Invalidar registra el token descartado y pasa al siguiente
func (f *tokensFalsos) Invalidar(tok string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.invalidados = append(f.invalidados, tok)
	f.actual++
}

// levantarCatalogo arranca un catálogo falso con el handler indicado y devuelve el cliente
func levantarCatalogo(t *testing.T, h http.HandlerFunc, tokens *tokensFalsos) *Cliente {
	t.Helper()
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	return Nuevo(Opciones{BaseURL: srv.URL, Tokens: tokens, Timeout: time.Second, Plazo: 300 * time.Millisecond})
}

// TestListarEventosExitoso revisa la llamada completa: headers, ruta y conversión de fechas
func TestListarEventosExitoso(t *testing.T) {
	cli := levantarCatalogo(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path != "/eventos" {
			t.Errorf("petición = %s %s", r.Method, r.URL.Path)
		}
		if got := r.Header.Get("Authorization"); got != "Bearer token-0" {
			t.Errorf("authorization = %q", got)
		}
		if ms, err := strconv.Atoi(r.Header.Get("X-Timeout-Ms")); err != nil || ms <= 0 || ms > 300 {
			t.Errorf("X-Timeout-Ms = %q", r.Header.Get("X-Timeout-Ms"))
		}
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"eventos":[
			{"id":"a","nombre":"Concierto","descripcion":"","fecha":"2026-12-05T00:30:00Z","ubicacion":"Guatemala","estado":"ACTIVO"},
			{"id":"b","nombre":"Teatro","descripcion":"x","fecha":"2026-12-06T15:30:00.123456Z","ubicacion":"Xela","estado":"CANCELADO","campoNuevo":1}
		]}`)
	}, &tokensFalsos{})

	eventos, err := cli.ListarEventos(context.Background())
	if err != nil {
		t.Fatalf("no esperaba error: %v", err)
	}
	if len(eventos) != 2 {
		t.Fatalf("eventos = %d", len(eventos))
	}
	esperada := time.Date(2026, 12, 5, 0, 30, 0, 0, time.UTC)
	if !eventos[0].Fecha.Equal(esperada) || eventos[0].Estado != resumen.EstadoActivo {
		t.Errorf("evento 0 = %+v", eventos[0])
	}
	if eventos[1].Fecha.Nanosecond() != 123456000 || eventos[1].Estado != resumen.EstadoCancelado {
		t.Errorf("evento 1 = %+v", eventos[1])
	}
}

// TestListaVacia revisa que {"eventos":[]} sea éxito y no error
func TestListaVacia(t *testing.T) {
	cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, `{"eventos":[]}`)
	}, &tokensFalsos{})

	eventos, err := cli.ListarEventos(context.Background())
	if err != nil || len(eventos) != 0 {
		t.Fatalf("eventos=%v err=%v", eventos, err)
	}
}

// TestRechazosDeSeguridad revisa 401 y 403 con el WWW-Authenticate que manda Spring Security
func TestRechazosDeSeguridad(t *testing.T) {
	casos := []struct {
		nombre, cabecera, codigo, mensaje string
		status                            int
	}{
		{"audiencia", `Bearer error="invalid_token", error_description="The required audience is missing", error_uri="https://tools.ietf.org/html/rfc6750#section-3.1"`,
			CodigoNoAutenticado, "The required audience is missing", http.StatusUnauthorized},
		{"sin rol", `Bearer error="insufficient_scope", error_description="The request requires higher privileges than provided by the access token."`,
			CodigoPermisoDenegado, "The request requires higher privileges than provided by the access token.", http.StatusForbidden},
		{"sin detalle", `Bearer`, CodigoNoAutenticado, "", http.StatusUnauthorized},
	}
	for _, c := range casos {
		t.Run(c.nombre, func(t *testing.T) {
			cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("WWW-Authenticate", c.cabecera)
				w.WriteHeader(c.status)
			}, &tokensFalsos{})

			_, err := cli.ListarEventos(context.Background())
			var ec *ErrorCatalogo
			if !errors.As(err, &ec) {
				t.Fatalf("esperaba ErrorCatalogo, vino %v", err)
			}
			if ec.Status != c.status || ec.Codigo != c.codigo || ec.Mensaje != c.mensaje {
				t.Errorf("error = %+v", ec)
			}
		})
	}
}

// TestErroresDelServidor revisa 504, 503 y 500 con el cuerpo {"codigo","mensaje"} de Catálogo
func TestErroresDelServidor(t *testing.T) {
	casos := []struct {
		status int
		cuerpo string
		codigo string
	}{
		{http.StatusGatewayTimeout, `{"codigo":"DEADLINE_EXCEEDED","mensaje":"Plazo de la peticion agotado"}`, CodigoPlazoAgotado},
		{http.StatusServiceUnavailable, `{"codigo":"UNAVAILABLE","mensaje":"Almacenamiento no disponible"}`, "UNAVAILABLE"},
		{http.StatusInternalServerError, `{"codigo":"INTERNAL","mensaje":"Error interno"}`, "INTERNAL"},
		{http.StatusBadGateway, `<html>proxy</html>`, CodigoRespuestaInesperada},
		{http.StatusGatewayTimeout, ``, CodigoPlazoAgotado},
	}
	for _, c := range casos {
		t.Run(strconv.Itoa(c.status)+c.codigo, func(t *testing.T) {
			cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(c.status)
				fmt.Fprint(w, c.cuerpo)
			}, &tokensFalsos{})

			_, err := cli.ListarEventos(context.Background())
			var ec *ErrorCatalogo
			if !errors.As(err, &ec) || ec.Codigo != c.codigo || ec.Status != c.status {
				t.Fatalf("error = %v", err)
			}
		})
	}
}

// TestRespuestasMalformadas revisa que no se entregue un resumen con datos rotos
func TestRespuestasMalformadas(t *testing.T) {
	casos := map[string]string{
		"json roto":       `{"eventos":[`,
		"sin eventos":     `{}`,
		"fecha sin zona":  `{"eventos":[{"id":"a","fecha":"2026-12-05T00:30:00","estado":"ACTIVO"}]}`,
		"fecha no válida": `{"eventos":[{"id":"a","fecha":"ayer","estado":"ACTIVO"}]}`,
	}
	for nombre, cuerpo := range casos {
		t.Run(nombre, func(t *testing.T) {
			cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
				fmt.Fprint(w, cuerpo)
			}, &tokensFalsos{})

			_, err := cli.ListarEventos(context.Background())
			var ec *ErrorCatalogo
			if !errors.As(err, &ec) || ec.Codigo != CodigoRespuestaInvalida {
				t.Fatalf("esperaba %s, vino %v", CodigoRespuestaInvalida, err)
			}
		})
	}
}

// TestCatalogoLentoOApagado revisa que un Catálogo lento o apagado dé un error controlado y nunca una lista vacía
func TestCatalogoLentoOApagado(t *testing.T) {
	t.Run("lento", func(t *testing.T) {
		cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
			time.Sleep(1500 * time.Millisecond)
		}, &tokensFalsos{})
		cli.timeout = 100 * time.Millisecond

		inicio := time.Now()
		_, err := cli.ListarEventos(context.Background())
		var ec *ErrorCatalogo
		if !errors.As(err, &ec) || ec.Codigo != CodigoPlazoAgotado {
			t.Fatalf("esperaba %s, vino %v", CodigoPlazoAgotado, err)
		}
		if time.Since(inicio) > time.Second {
			t.Errorf("tardó demasiado: %v", time.Since(inicio))
		}
	})

	t.Run("apagado", func(t *testing.T) {
		srv := httptest.NewServer(http.NotFoundHandler())
		url := srv.URL
		srv.Close()
		cli := Nuevo(Opciones{BaseURL: url, Tokens: &tokensFalsos{}, Timeout: time.Second, Plazo: time.Second})

		_, err := cli.ListarEventos(context.Background())
		var ec *ErrorCatalogo
		if !errors.As(err, &ec) || ec.Codigo != CodigoNoDisponible {
			t.Fatalf("esperaba %s, vino %v", CodigoNoDisponible, err)
		}
	})
}

// TestErrorDeTokenNoLlamaACatalogo revisa que sin token no se haga la petición a Catálogo
func TestErrorDeTokenNoLlamaACatalogo(t *testing.T) {
	errToken := errors.New("keycloak caido")
	llamado := false
	cli := levantarCatalogo(t, func(http.ResponseWriter, *http.Request) { llamado = true },
		&tokensFalsos{errorDeToken: errToken})

	if _, err := cli.ListarEventos(context.Background()); !errors.Is(err, errToken) {
		t.Fatalf("esperaba el error del token, vino %v", err)
	}
	if llamado {
		t.Error("no debía llamar a catálogo sin token")
	}
}

// TestPlazoNoSuperaElContexto revisa que X-Timeout-Ms no sea mayor que lo que queda de tiempo
func TestPlazoNoSuperaElContexto(t *testing.T) {
	var recibido int
	cli := levantarCatalogo(t, func(w http.ResponseWriter, r *http.Request) {
		recibido, _ = strconv.Atoi(r.Header.Get("X-Timeout-Ms"))
		fmt.Fprint(w, `{"eventos":[]}`)
	}, &tokensFalsos{})
	cli.plazo = 3 * time.Second

	ctx, cancelar := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancelar()
	if _, err := cli.ListarEventos(ctx); err != nil {
		t.Fatal(err)
	}
	if recibido <= 0 || recibido > 200 {
		t.Errorf("X-Timeout-Ms = %d, esperaba entre 1 y 200", recibido)
	}
}

// TestReintentaUnaVezAnte401 revisa que un 401 provoque exactamente un reintento con token nuevo
func TestReintentaUnaVezAnte401(t *testing.T) {
	var tokensRecibidos []string
	var mu sync.Mutex
	tokens := &tokensFalsos{}
	cli := levantarCatalogo(t, func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		tokensRecibidos = append(tokensRecibidos, r.Header.Get("Authorization"))
		mu.Unlock()
		if r.Header.Get("Authorization") == "Bearer token-0" {
			w.Header().Set("WWW-Authenticate", `Bearer error="invalid_token", error_description="Jwt expired"`)
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		fmt.Fprint(w, `{"eventos":[]}`)
	}, tokens)

	if _, err := cli.ListarEventos(context.Background()); err != nil {
		t.Fatalf("esperaba éxito en el reintento, vino %v", err)
	}
	if len(tokensRecibidos) != 2 || tokensRecibidos[1] != "Bearer token-1" {
		t.Errorf("tokens recibidos = %v", tokensRecibidos)
	}
	if len(tokens.invalidados) != 1 || tokens.invalidados[0] != "token-0" {
		t.Errorf("invalidados = %v", tokens.invalidados)
	}
}

// TestNoReintentaMasDeUnaVez es el caso de audiencia mala: el 401 sigue y no hay ciclo
func TestNoReintentaMasDeUnaVez(t *testing.T) {
	var llamadas int
	var mu sync.Mutex
	cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
		mu.Lock()
		llamadas++
		mu.Unlock()
		w.Header().Set("WWW-Authenticate", `Bearer error="invalid_token", error_description="The required audience is missing"`)
		w.WriteHeader(http.StatusUnauthorized)
	}, &tokensFalsos{})

	_, err := cli.ListarEventos(context.Background())
	var ec *ErrorCatalogo
	if !errors.As(err, &ec) || ec.Codigo != CodigoNoAutenticado {
		t.Fatalf("esperaba %s, vino %v", CodigoNoAutenticado, err)
	}
	if llamadas != 2 {
		t.Errorf("llamadas = %d, esperaba 2 (original + un reintento)", llamadas)
	}
}

// TestNoReintentaAnte403 revisa que un rol insuficiente no se reintente
func TestNoReintentaAnte403(t *testing.T) {
	var llamadas int
	var mu sync.Mutex
	tokens := &tokensFalsos{}
	cli := levantarCatalogo(t, func(w http.ResponseWriter, _ *http.Request) {
		mu.Lock()
		llamadas++
		mu.Unlock()
		w.Header().Set("WWW-Authenticate", `Bearer error="insufficient_scope"`)
		w.WriteHeader(http.StatusForbidden)
	}, tokens)

	if _, err := cli.ListarEventos(context.Background()); err == nil {
		t.Fatal("esperaba error")
	}
	if llamadas != 1 || len(tokens.invalidados) != 0 {
		t.Errorf("llamadas=%d invalidados=%v", llamadas, tokens.invalidados)
	}
}
