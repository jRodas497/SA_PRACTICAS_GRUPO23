package token

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

// keycloakFalso simula el token endpoint y cuenta cuántas solicitudes recibió.
type keycloakFalso struct {
	llamadas  atomic.Int64
	expiresIn int64
	demora    time.Duration
	status    int    // si no es 0 responde ese status con un error OAuth
	cuerpo    string // si no es vacío responde este cuerpo tal cual con 200
}

// handler revisa la solicitud como lo haría Keycloak y responde según la configuración.
func (k *keycloakFalso) handler(t *testing.T) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		n := k.llamadas.Add(1)
		if k.demora > 0 {
			time.Sleep(k.demora)
		}

		// reviso que venga exactamente lo que pide el flujo client credentials
		if r.Method != http.MethodPost {
			t.Errorf("método = %s", r.Method)
		}
		if ct := r.Header.Get("Content-Type"); ct != "application/x-www-form-urlencoded" {
			t.Errorf("content-type = %q", ct)
		}
		if err := r.ParseForm(); err != nil || r.PostForm.Get("grant_type") != "client_credentials" {
			t.Errorf("grant_type = %q", r.PostForm.Get("grant_type"))
		}
		if r.PostForm.Has("client_secret") {
			t.Error("el secret no debe ir en el cuerpo, va en el header Basic")
		}
		id, secret, ok := r.BasicAuth()
		if !ok || id != "ticketera-reportes" || secret != "secreto-prueba" {
			t.Errorf("basic auth incorrecto: ok=%v id=%q", ok, id)
		}

		w.Header().Set("Content-Type", "application/json")
		if k.status != 0 {
			w.WriteHeader(k.status)
			fmt.Fprint(w, `{"error":"invalid_client","error_description":"Invalid client or Invalid client credentials"}`)
			return
		}
		if k.cuerpo != "" {
			fmt.Fprint(w, k.cuerpo)
			return
		}
		fmt.Fprintf(w, `{"access_token":"token-%d","token_type":"Bearer","expires_in":%d}`, n, k.expiresIn)
	}
}

// levantar arranca el keycloak falso y devuelve un proveedor apuntando a él.
func levantar(t *testing.T, k *keycloakFalso, timeout time.Duration) *Proveedor {
	t.Helper()
	srv := httptest.NewServer(k.handler(t))
	t.Cleanup(srv.Close)
	return Nuevo(Opciones{
		URLToken:     srv.URL + "/realms/ticketera/protocol/openid-connect/token",
		ClientID:     "ticketera-reportes",
		ClientSecret: "secreto-prueba",
		Timeout:      timeout,
	})
}

// TestObtieneToken revisa el caso feliz: Keycloak responde y se devuelve el access token.
func TestObtieneToken(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300}
	p := levantar(t, k, time.Second)

	tok, err := p.Token(context.Background())
	if err != nil {
		t.Fatalf("no esperaba error: %v", err)
	}
	if tok != "token-1" {
		t.Errorf("token = %q", tok)
	}
	if p.Solicitudes() != 1 {
		t.Errorf("solicitudes = %d", p.Solicitudes())
	}
}

// TestCredencialesInvalidas revisa que un 401 de Keycloak se convierta en un ErrorToken claro.
func TestCredencialesInvalidas(t *testing.T) {
	k := &keycloakFalso{status: http.StatusUnauthorized}
	p := levantar(t, k, time.Second)

	_, err := p.Token(context.Background())
	var et *ErrorToken
	if !errors.As(err, &et) {
		t.Fatalf("esperaba ErrorToken, vino %v", err)
	}
	if et.Status != http.StatusUnauthorized || et.Codigo != "invalid_client" {
		t.Errorf("error = %+v", et)
	}
}

// TestRespuestasInvalidas revisa que no se acepte un token incompleto o con datos raros.
func TestRespuestasInvalidas(t *testing.T) {
	casos := map[string]string{
		"sin token":       `{"token_type":"Bearer","expires_in":300}`,
		"tipo incorrecto": `{"access_token":"x","token_type":"MAC","expires_in":300}`,
		"expira en cero":  `{"access_token":"x","token_type":"Bearer","expires_in":0}`,
		"json roto":       `{"access_token":`,
	}
	for nombre, cuerpo := range casos {
		t.Run(nombre, func(t *testing.T) {
			p := levantar(t, &keycloakFalso{cuerpo: cuerpo}, time.Second)
			_, err := p.Token(context.Background())
			var et *ErrorToken
			if !errors.As(err, &et) || et.Codigo != CodigoRespuestaInvalida {
				t.Fatalf("esperaba %s, vino %v", CodigoRespuestaInvalida, err)
			}
		})
	}
}

// TestKeycloakLento revisa que el timeout corte la solicitud y no se quede esperando.
func TestKeycloakLento(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300, demora: 500 * time.Millisecond}
	p := levantar(t, k, 50*time.Millisecond)

	inicio := time.Now()
	_, err := p.Token(context.Background())
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("esperaba timeout, vino %v", err)
	}
	if time.Since(inicio) > 400*time.Millisecond {
		t.Errorf("tardó demasiado: %v", time.Since(inicio))
	}
}

// TestKeycloakApagado revisa el error cuando no hay nadie escuchando en la URL.
func TestKeycloakApagado(t *testing.T) {
	srv := httptest.NewServer(http.NotFoundHandler())
	url := srv.URL
	srv.Close()

	p := Nuevo(Opciones{URLToken: url, ClientID: "a", ClientSecret: "b", Timeout: time.Second})
	_, err := p.Token(context.Background())
	var et *ErrorToken
	if !errors.As(err, &et) || et.Codigo != CodigoNoDisponible {
		t.Fatalf("esperaba %s, vino %v", CodigoNoDisponible, err)
	}
}
