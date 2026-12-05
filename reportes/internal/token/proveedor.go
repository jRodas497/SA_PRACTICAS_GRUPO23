// Package token obtiene el access token del Servicio de Reportes con el flujo Client Credentials.
package token

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// tamañoMaximoRespuesta limita cuánto leo del body de Keycloak para no cargar respuestas gigantes.
const tamañoMaximoRespuesta = 1 << 20

// Códigos propios para cuando el problema no viene en la respuesta de Keycloak.
const (
	CodigoNoDisponible      = "KEYCLOAK_NO_DISPONIBLE"
	CodigoRespuestaInvalida = "RESPUESTA_INVALIDA"
)

// ErrorToken describe por qué no se pudo conseguir un token, sin incluir credenciales.
type ErrorToken struct {
	Status      int    // status HTTP de Keycloak, 0 si ni siquiera hubo respuesta
	Codigo      string // el campo "error" de Keycloak (ej. invalid_client) o uno de los códigos propios
	Descripcion string // el campo "error_description" de Keycloak o una explicación corta
	Causa       error
}

// Error arma el mensaje legible del error.
func (e *ErrorToken) Error() string {
	msg := fmt.Sprintf("no se pudo obtener token de servicio: %s", e.Codigo)
	if e.Status != 0 {
		msg += fmt.Sprintf(" (status %d)", e.Status)
	}
	if e.Descripcion != "" {
		msg += ": " + e.Descripcion
	}
	return msg
}

// Unwrap deja revisar la causa con errors.Is, por ejemplo context.DeadlineExceeded.
func (e *ErrorToken) Unwrap() error { return e.Causa }

// Opciones agrupa lo que necesita el proveedor para pedir tokens.
type Opciones struct {
	URLToken     string
	ClientID     string
	ClientSecret string
	Timeout      time.Duration    // tiempo máximo de cada solicitud a Keycloak
	Margen       time.Duration    // cuánto antes de vencer se pide uno nuevo
	Cliente      *http.Client     // opcional, si viene nil uso uno propio
	Log          *slog.Logger     // opcional
	Ahora        func() time.Time // opcional, lo uso en las pruebas para mover el reloj
}

// Proveedor pide access tokens a Keycloak usando la identidad propia del servicio
// y los guarda en memoria para reutilizarlos mientras sigan vigentes.
type Proveedor struct {
	urlToken     string
	clientID     string
	clientSecret string
	timeout      time.Duration
	margen       time.Duration
	cliente      *http.Client
	log          *slog.Logger
	ahora        func() time.Time

	// mu protege el token guardado; renovacion deja que solo una goroutine hable con Keycloak a la vez
	mu         sync.RWMutex
	token      string
	renovarEn  time.Time // a partir de aquí ya no lo reutilizo
	vence      time.Time // momento en que Keycloak lo da por vencido
	renovacion chan struct{}

	solicitudes atomic.Int64 // cuántas veces se le pidió token a Keycloak
}

// respuestaToken es la parte de la respuesta del token endpoint que me interesa.
type respuestaToken struct {
	AccessToken string `json:"access_token"`
	TokenType   string `json:"token_type"`
	ExpiresIn   int64  `json:"expires_in"`
}

// respuestaError es el formato de error estándar de OAuth 2.0 que devuelve Keycloak.
type respuestaError struct {
	Error            string `json:"error"`
	ErrorDescription string `json:"error_description"`
}

// Nuevo recibe las opciones y devuelve el proveedor listo para usar.
func Nuevo(op Opciones) *Proveedor {
	// si no me pasan cliente HTTP armo uno; el timeout lo controlo con el contexto de cada solicitud
	cliente := op.Cliente
	if cliente == nil {
		cliente = &http.Client{}
	}
	log := op.Log
	if log == nil {
		log = slog.New(slog.NewTextHandler(io.Discard, nil))
	}
	timeout := op.Timeout
	if timeout <= 0 {
		timeout = 5 * time.Second
	}
	margen := op.Margen
	if margen < 0 {
		margen = 0
	}
	ahora := op.Ahora
	if ahora == nil {
		ahora = time.Now
	}
	return &Proveedor{
		urlToken:     op.URLToken,
		clientID:     op.ClientID,
		clientSecret: op.ClientSecret,
		timeout:      timeout,
		margen:       margen,
		cliente:      cliente,
		log:          log.With("componente", "token"),
		ahora:        ahora,
		// canal de capacidad 1: funciona como mutex pero puedo cancelarlo con el contexto
		renovacion: make(chan struct{}, 1),
	}
}

// Token devuelve un access token vigente. Reutiliza el guardado y solo le pide uno nuevo
// a Keycloak cuando no hay o cuando ya está dentro del margen de renovación.
func (p *Proveedor) Token(ctx context.Context) (string, error) {
	// primero reviso la caché sin bloquear a nadie más
	if tok, ok := p.vigente(); ok {
		p.log.Info("token reutilizado de cache", "solicitudes_keycloak", p.solicitudes.Load())
		return tok, nil
	}

	// tomo el turno de renovación; si el contexto se cancela mientras espero, me salgo
	select {
	case p.renovacion <- struct{}{}:
	case <-ctx.Done():
		return "", ctx.Err()
	}
	defer func() { <-p.renovacion }()

	// vuelvo a revisar porque otra goroutine pudo haberlo renovado mientras yo esperaba
	if tok, ok := p.vigente(); ok {
		p.log.Info("token renovado por otra peticion, lo reutilizo", "solicitudes_keycloak", p.solicitudes.Load())
		return tok, nil
	}

	p.log.Info("token ausente o por vencer, pido uno nuevo")
	obtenido := p.ahora()
	r, err := p.solicitar(ctx)
	if err != nil {
		// si falla no toco lo guardado; el siguiente intento vuelve a pedir, sin ciclos
		return "", err
	}
	p.guardar(r, obtenido)
	return r.AccessToken, nil
}

// Invalidar descarta el token guardado si sigue siendo el que se usó. Sirve cuando Catálogo
// responde 401 y se quiere reintentar una sola vez con un token nuevo.
func (p *Proveedor) Invalidar(tokenUsado string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	// solo lo borro si es el mismo, para no tirar uno que otra petición acaba de renovar
	if p.token != "" && p.token == tokenUsado {
		p.token = ""
		p.log.Warn("token invalidado por rechazo de catalogo")
	}
}

// vigente devuelve el token guardado si todavía no llegó a su momento de renovación.
func (p *Proveedor) vigente() (string, bool) {
	p.mu.RLock()
	defer p.mu.RUnlock()
	if p.token == "" || !p.ahora().Before(p.renovarEn) {
		return "", false
	}
	return p.token, true
}

// guardar deja el token en memoria y calcula cuándo hay que renovarlo.
func (p *Proveedor) guardar(r respuestaToken, obtenido time.Time) {
	vida := time.Duration(r.ExpiresIn) * time.Second

	// si la vida del token es menor o igual al margen, uso la mitad de la vida como margen
	// para no quedarme pidiendo un token en cada llamada
	margen := p.margen
	if margen >= vida {
		margen = vida / 2
	}

	p.mu.Lock()
	defer p.mu.Unlock()
	// cuento desde antes de mandar la solicitud, así me quedo del lado seguro
	p.token = r.AccessToken
	p.vence = obtenido.Add(vida)
	p.renovarEn = p.vence.Add(-margen)
	p.log.Info("token guardado en cache",
		"vence", p.vence.Format(time.RFC3339), "renovar_en", p.renovarEn.Format(time.RFC3339))
}

// Solicitudes devuelve cuántas veces se ha pedido token a Keycloak desde que arrancó el servicio.
func (p *Proveedor) Solicitudes() int64 {
	return p.solicitudes.Load()
}

// solicitar hace el POST al token endpoint con grant_type=client_credentials y valida la respuesta.
func (p *Proveedor) solicitar(ctx context.Context) (respuestaToken, error) {
	ctx, cancelar := context.WithTimeout(ctx, p.timeout)
	defer cancelar()

	// el cuerpo va como formulario, solo con el grant; las credenciales van en el header
	cuerpo := url.Values{"grant_type": {"client_credentials"}}.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.urlToken, strings.NewReader(cuerpo))
	if err != nil {
		return respuestaToken{}, &ErrorToken{Codigo: CodigoNoDisponible, Descripcion: "URL del token endpoint inválida", Causa: err}
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Accept", "application/json")
	// uso client_secret_basic; el RFC 6749 pide codificar id y secret antes de meterlos en Basic
	req.SetBasicAuth(url.QueryEscape(p.clientID), url.QueryEscape(p.clientSecret))

	numero := p.solicitudes.Add(1)
	inicio := time.Now()
	resp, err := p.cliente.Do(req)
	if err != nil {
		// aquí caen conexión rechazada, DNS y timeout; no hay status porque no hubo respuesta
		p.log.Error("keycloak no respondio", "solicitud", numero, "latencia_ms", time.Since(inicio).Milliseconds(), "error", err.Error())
		return respuestaToken{}, &ErrorToken{Codigo: CodigoNoDisponible, Descripcion: "no hubo respuesta del token endpoint", Causa: err}
	}
	defer resp.Body.Close()

	datos, err := io.ReadAll(io.LimitReader(resp.Body, tamañoMaximoRespuesta))
	if err != nil {
		return respuestaToken{}, &ErrorToken{Status: resp.StatusCode, Codigo: CodigoNoDisponible, Descripcion: "no se pudo leer la respuesta", Causa: err}
	}

	if resp.StatusCode != http.StatusOK {
		// keycloak manda {"error","error_description"}; eso sí lo puedo registrar porque no trae secretos
		var re respuestaError
		_ = json.Unmarshal(datos, &re)
		codigo := re.Error
		if codigo == "" {
			codigo = CodigoRespuestaInvalida
		}
		p.log.Error("keycloak rechazo la solicitud de token",
			"solicitud", numero, "status", resp.StatusCode, "codigo", codigo, "descripcion", re.ErrorDescription,
			"latencia_ms", time.Since(inicio).Milliseconds())
		return respuestaToken{}, &ErrorToken{Status: resp.StatusCode, Codigo: codigo, Descripcion: re.ErrorDescription}
	}

	var r respuestaToken
	if err := json.Unmarshal(datos, &r); err != nil {
		return respuestaToken{}, &ErrorToken{Status: resp.StatusCode, Codigo: CodigoRespuestaInvalida, Descripcion: "el JSON del token no se pudo leer", Causa: err}
	}
	if err := validar(r); err != nil {
		p.log.Error("respuesta de token invalida", "solicitud", numero, "error", err.Error())
		return respuestaToken{}, &ErrorToken{Status: resp.StatusCode, Codigo: CodigoRespuestaInvalida, Descripcion: err.Error()}
	}

	// registro que se obtuvo, pero nunca el token
	p.log.Info("token de servicio obtenido",
		"solicitud", numero, "expires_in", r.ExpiresIn, "latencia_ms", time.Since(inicio).Milliseconds())
	return r, nil
}

// validar revisa que la respuesta tenga lo mínimo para poder usar el token.
func validar(r respuestaToken) error {
	var errs []error
	if r.AccessToken == "" {
		errs = append(errs, errors.New("falta access_token"))
	}
	if !strings.EqualFold(r.TokenType, "Bearer") {
		errs = append(errs, fmt.Errorf("token_type inesperado %q", r.TokenType))
	}
	if r.ExpiresIn <= 0 {
		errs = append(errs, fmt.Errorf("expires_in inválido %d", r.ExpiresIn))
	}
	return errors.Join(errs...)
}
