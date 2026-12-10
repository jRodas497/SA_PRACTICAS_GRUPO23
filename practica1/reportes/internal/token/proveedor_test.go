package token

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync"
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

// reloj es un reloj falso para avanzar el tiempo en las pruebas sin esperar de verdad.
type reloj struct {
	mu    sync.Mutex
	ahora time.Time
}

// Ahora devuelve la hora actual del reloj falso.
func (r *reloj) Ahora() time.Time {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.ahora
}

// Avanzar mueve el reloj hacia adelante.
func (r *reloj) Avanzar(d time.Duration) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.ahora = r.ahora.Add(d)
}

// levantarConReloj arranca el keycloak falso y un proveedor con margen y reloj controlados.
func levantarConReloj(t *testing.T, k *keycloakFalso, margen time.Duration) (*Proveedor, *reloj) {
	t.Helper()
	srv := httptest.NewServer(k.handler(t))
	t.Cleanup(srv.Close)
	r := &reloj{ahora: time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)}
	p := Nuevo(Opciones{
		URLToken:     srv.URL,
		ClientID:     "ticketera-reportes",
		ClientSecret: "secreto-prueba",
		Timeout:      time.Second,
		Margen:       margen,
		Ahora:        r.Ahora,
	})
	return p, r
}

// TestReutilizaTokenVigente revisa que varias llamadas seguidas usen una sola solicitud de token
func TestReutilizaTokenVigente(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300}
	p, r := levantarConReloj(t, k, 30*time.Second)

	for i := 0; i < 5; i++ {
		tok, err := p.Token(context.Background())
		if err != nil || tok != "token-1" {
			t.Fatalf("llamada %d: tok=%q err=%v", i, tok, err)
		}
		r.Avanzar(time.Minute)
	}
	// avancé hasta el minuto 4 en la última llamada y el token vence en el minuto 5
	if k.llamadas.Load() != 1 {
		t.Errorf("keycloak recibió %d solicitudes, esperaba 1", k.llamadas.Load())
	}
}

// TestRenuevaAntesDeVencer revisa que dentro del margen se pida otro token y todo siga funcionando
func TestRenuevaAntesDeVencer(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300}
	p, r := levantarConReloj(t, k, 30*time.Second)

	if tok, _ := p.Token(context.Background()); tok != "token-1" {
		t.Fatalf("primer token = %q", tok)
	}

	// a los 269 s todavía estoy fuera del margen de 30 s
	r.Avanzar(269 * time.Second)
	if tok, _ := p.Token(context.Background()); tok != "token-1" {
		t.Fatalf("a los 269 s esperaba reutilizar, vino %q", tok)
	}

	// a los 270 s ya entré al margen, tiene que pedir uno nuevo
	r.Avanzar(time.Second)
	tok, err := p.Token(context.Background())
	if err != nil || tok != "token-2" {
		t.Fatalf("a los 270 s esperaba token-2, vino %q err=%v", tok, err)
	}
	if k.llamadas.Load() != 2 {
		t.Errorf("solicitudes = %d", k.llamadas.Load())
	}
}

// TestMargenMayorQueLaVida revisa que con un token muy corto no se pida uno en cada llamada.
func TestMargenMayorQueLaVida(t *testing.T) {
	k := &keycloakFalso{expiresIn: 20}
	p, r := levantarConReloj(t, k, 30*time.Second)

	p.Token(context.Background())
	// con vida de 20 s el margen baja a 10 s, entonces a los 9 s todavía lo reutilizo
	r.Avanzar(9 * time.Second)
	p.Token(context.Background())
	if k.llamadas.Load() != 1 {
		t.Fatalf("a los 9 s esperaba 1 solicitud, hubo %d", k.llamadas.Load())
	}
	r.Avanzar(time.Second)
	p.Token(context.Background())
	if k.llamadas.Load() != 2 {
		t.Fatalf("a los 10 s esperaba 2 solicitudes, hubo %d", k.llamadas.Load())
	}
}

// TestRenovacionConcurrente revisa que muchas peticiones al mismo tiempo provoquen una sola solicitud.
func TestRenovacionConcurrente(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300, demora: 50 * time.Millisecond}
	p, _ := levantarConReloj(t, k, 30*time.Second)

	var wg sync.WaitGroup
	errs := make(chan error, 20)
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if tok, err := p.Token(context.Background()); err != nil || tok != "token-1" {
				errs <- fmt.Errorf("tok=%q err=%v", tok, err)
			}
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Error(err)
	}
	if k.llamadas.Load() != 1 {
		t.Errorf("keycloak recibió %d solicitudes, esperaba 1", k.llamadas.Load())
	}
}

// TestErrorNoSeGuardaNiHaceCiclos revisa que un fallo no deje token guardado ni reintente solo
func TestErrorNoSeGuardaNiHaceCiclos(t *testing.T) {
	k := &keycloakFalso{status: http.StatusUnauthorized}
	p, _ := levantarConReloj(t, k, 30*time.Second)

	for i := 0; i < 3; i++ {
		if _, err := p.Token(context.Background()); err == nil {
			t.Fatal("esperaba error")
		}
	}
	// cada llamada hizo exactamente un intento, no hubo reintentos escondidos
	if k.llamadas.Load() != 3 {
		t.Errorf("solicitudes = %d, esperaba 3", k.llamadas.Load())
	}
}

// TestInvalidarFuerzaTokenNuevo revisa el reintento después de un 401 de Catálogo.
func TestInvalidarFuerzaTokenNuevo(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300}
	p, _ := levantarConReloj(t, k, 30*time.Second)

	viejo, _ := p.Token(context.Background())

	// invalidar con un token distinto no debe borrar el guardado
	p.Invalidar("otro-token")
	if tok, _ := p.Token(context.Background()); tok != viejo {
		t.Fatalf("no debía cambiar, vino %q", tok)
	}

	p.Invalidar(viejo)
	nuevo, err := p.Token(context.Background())
	if err != nil || nuevo == viejo {
		t.Fatalf("esperaba token nuevo, vino %q err=%v", nuevo, err)
	}
}

// TestContextoCanceladoMientrasEspera revisa que no se quede bloqueado esperando el turno.
func TestContextoCanceladoMientrasEspera(t *testing.T) {
	k := &keycloakFalso{expiresIn: 300, demora: 300 * time.Millisecond}
	p, _ := levantarConReloj(t, k, 30*time.Second)

	// una goroutine toma el turno y se queda esperando a keycloak
	go p.Token(context.Background())
	time.Sleep(50 * time.Millisecond)

	ctx, cancelar := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancelar()
	if _, err := p.Token(ctx); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("esperaba que se cancelara la espera, vino %v", err)
	}
}
