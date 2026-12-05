// este package es el adaptador que consume el Servicio de Catálogo por HTTP
// Los tipos siguen el mapeo JSON del contrato proto/catalogo.proto
package catalogo

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"regexp"
	"strconv"
	"time"

	"ticketera/reportes/internal/resumen"
)

// tamañoMaximoRespuesta limita lo que leo de Catálogo
const tamañoMaximoRespuesta = 8 << 20

// Códigos con los que se clasificanlos fallos de Catálogo
const (
	CodigoNoAutenticado       = "UNAUTHENTICATED"
	CodigoPermisoDenegado     = "PERMISSION_DENIED"
	CodigoPlazoAgotado        = "DEADLINE_EXCEEDED"
	CodigoNoDisponible        = "CATALOGO_NO_DISPONIBLE"
	CodigoRespuestaInvalida   = "RESPUESTA_INVALIDA"
	CodigoRespuestaInesperada = "RESPUESTA_INESPERADA"
)

// ErrorCatalogo describe por qué falló la llamada a Catálogo
type ErrorCatalogo struct {
	Status  int    // status HTTP que responde Catálogo, 0 si no hay respuesta
	Codigo  string // UNAUTHENTICATED, PERMISSION_DENIED, DEADLINE_EXCEEDED, etc.
	Mensaje string // detalle sin datos sensibles (ej. error_description del WWW-Authenticate)
	Causa   error
}

// Error arma el mensaje legible del error
func (e *ErrorCatalogo) Error() string {
	msg := "catalogo fallo: " + e.Codigo
	if e.Status != 0 {
		msg += fmt.Sprintf(" (status %d)", e.Status)
	}
	if e.Mensaje != "" {
		msg += ": " + e.Mensaje
	}
	return msg
}

// Unwrap deja revisar la causa original
func (e *ErrorCatalogo) Unwrap() error { return e.Causa }

// ProveedorToken es lo que el cliente necesita del paquete token
type ProveedorToken interface {
	Token(ctx context.Context) (string, error)
	Invalidar(tokenUsado string)
}

// Opciones agrupa la configuración del cliente.
type Opciones struct {
	BaseURL string         // ej. http://catalogo:18081, sin barra final
	Tokens  ProveedorToken // de donde sale el access token de servicio
	Timeout time.Duration  // tiempo máximo de cada intento contra Catálogo
	Plazo   time.Duration  // lo que se manda en X-Timeout-Ms
	Cliente *http.Client   // opcional
	Log     *slog.Logger   // opcional
}

// Cliente llama a ListarEventos con la identidad propia del Servicio de Reportes
type Cliente struct {
	baseURL string
	tokens  ProveedorToken
	timeout time.Duration
	plazo   time.Duration
	http    *http.Client
	log     *slog.Logger
}

// eventoJSON es el mensaje Evento del proto en su forma JSON
type eventoJSON struct {
	ID          string `json:"id"`          // campo 1, UUID
	Nombre      string `json:"nombre"`      // campo 2
	Descripcion string `json:"descripcion"` // campo 3
	Fecha       string `json:"fecha"`       // campo 4, google.protobuf.Timestamp en RFC 3339 UTC
	Ubicacion   string `json:"ubicacion"`   // campo 5
	Estado      string `json:"estado"`      // campo 6, nombre del enum EstadoEvento
}

// listarEventosResponse es el mensaje ListarEventosResponse del proto en su forma JSON
type listarEventosResponse struct {
	Eventos *[]eventoJSON `json:"eventos"`
}

// errorJSON es el cuerpo de error que arma ApiExceptionHandler en Catálogo
type errorJSON struct {
	Codigo  string `json:"codigo"`
	Mensaje string `json:"mensaje"`
}

// Nuevo recibe las opciones y devuelve el cliente listo
func Nuevo(op Opciones) *Cliente {
	cliente := op.Cliente
	if cliente == nil {
		cliente = &http.Client{}
	}
	log := op.Log
	if log == nil {
		log = slog.New(slog.NewTextHandler(io.Discard, nil))
	}
	return &Cliente{
		baseURL: op.BaseURL,
		tokens:  op.Tokens,
		timeout: op.Timeout,
		plazo:   op.Plazo,
		http:    cliente,
		log:     log.With("componente", "catalogo"),
	}
}

// ListarEventos obtiene todos los eventos de Catálogo y los convierte al modelo del resumen
func (c *Cliente) ListarEventos(ctx context.Context) ([]resumen.Evento, error) {
	tok, err := c.tokens.Token(ctx)
	if err != nil {
		// el error del token ya viene clasificado
		return nil, err
	}
	return c.listarConToken(ctx, tok)
}

// listarConToken hace un intento de GET /eventos con el token indicado
func (c *Cliente) listarConToken(ctx context.Context, tok string) ([]resumen.Evento, error) {
	ctx, cancelar := context.WithTimeout(ctx, c.timeout)
	defer cancelar()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.baseURL+"/eventos", nil)
	if err != nil {
		return nil, &ErrorCatalogo{Codigo: CodigoNoDisponible, Mensaje: "CATALOGO_BASE_URL inválida", Causa: err}
	}
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("Accept", "application/json")
	req.Header.Set("X-Timeout-Ms", strconv.FormatInt(c.plazoParaEnviar(ctx).Milliseconds(), 10))

	inicio := time.Now()
	resp, err := c.http.Do(req)
	if err != nil {
		if errors.Is(err, context.DeadlineExceeded) {
			c.log.Error("catalogo no respondio a tiempo", "latencia_ms", time.Since(inicio).Milliseconds())
			return nil, &ErrorCatalogo{Codigo: CodigoPlazoAgotado, Mensaje: "catálogo no respondió dentro del timeout del cliente", Causa: err}
		}
		c.log.Error("no se pudo conectar con catalogo", "error", err.Error(), "latencia_ms", time.Since(inicio).Milliseconds())
		return nil, &ErrorCatalogo{Codigo: CodigoNoDisponible, Mensaje: "no hubo respuesta de catálogo", Causa: err}
	}
	defer resp.Body.Close()

	datos, err := io.ReadAll(io.LimitReader(resp.Body, tamañoMaximoRespuesta))
	if err != nil {
		return nil, &ErrorCatalogo{Status: resp.StatusCode, Codigo: CodigoNoDisponible, Mensaje: "no se pudo leer la respuesta", Causa: err}
	}
	latencia := time.Since(inicio).Milliseconds()

	if resp.StatusCode != http.StatusOK {
		e := clasificar(resp, datos)
		c.log.Error("catalogo rechazo ListarEventos",
			"status", e.Status, "codigo", e.Codigo, "detalle", e.Mensaje, "latencia_ms", latencia)
		return nil, e
	}

	eventos, err := convertir(datos)
	if err != nil {
		c.log.Error("respuesta de catalogo invalida", "error", err.Error(), "latencia_ms", latencia)
		return nil, err
	}
	c.log.Info("ListarEventos exitoso", "status", resp.StatusCode, "eventos", len(eventos), "latencia_ms", latencia)
	return eventos, nil
}

// plazoParaEnviar devuelve el menor entre el plazo configurado y lo que le queda al contexto
func (c *Cliente) plazoParaEnviar(ctx context.Context) time.Duration {
	plazo := c.plazo
	if limite, ok := ctx.Deadline(); ok {
		if queda := time.Until(limite); queda < plazo {
			plazo = queda
		}
	}
	// el catálogo ignora valores menores o iguales a cero
	if plazo < time.Millisecond {
		plazo = time.Millisecond
	}
	return plazo
}

// expresiones para sacar error y error_description del header WWW-Authenticate de Spring Security
var (
	reErrorBearer       = regexp.MustCompile(`error="([^"]*)"`)
	reDescripcionBearer = regexp.MustCompile(`error_description="([^"]*)"`)
)

// clasificar convierte una respuesta no exitosa de Catálogo en un ErrorCatalogo.
func clasificar(resp *http.Response, datos []byte) *ErrorCatalogo {
	e := &ErrorCatalogo{Status: resp.StatusCode}

	switch resp.StatusCode {
	case http.StatusUnauthorized, http.StatusForbidden:
		// spring security responde con cuerpo vacío; la causa viene en WWW-Authenticate
		if resp.StatusCode == http.StatusUnauthorized {
			e.Codigo = CodigoNoAutenticado
		} else {
			e.Codigo = CodigoPermisoDenegado
		}
		cabecera := resp.Header.Get("WWW-Authenticate")
		if m := reDescripcionBearer.FindStringSubmatch(cabecera); m != nil {
			e.Mensaje = m[1]
		} else if m := reErrorBearer.FindStringSubmatch(cabecera); m != nil {
			e.Mensaje = m[1]
		}
		return e
	}

	// para el resto se usa el formato {"codigo","mensaje"} de ApiExceptionHandler si viene
	var cuerpo errorJSON
	if json.Unmarshal(datos, &cuerpo) == nil && cuerpo.Codigo != "" {
		e.Codigo = cuerpo.Codigo
		e.Mensaje = cuerpo.Mensaje
		return e
	}
	if resp.StatusCode == http.StatusGatewayTimeout {
		e.Codigo = CodigoPlazoAgotado
		return e
	}
	e.Codigo = CodigoRespuestaInesperada
	return e
}

// convertir lee el JSON de ListarEventosResponse y lo pasa al modelo del resumen
func convertir(datos []byte) ([]resumen.Evento, error) {
	var r listarEventosResponse
	if err := json.Unmarshal(datos, &r); err != nil {
		return nil, &ErrorCatalogo{Status: http.StatusOK, Codigo: CodigoRespuestaInvalida, Mensaje: "el JSON no se pudo leer", Causa: err}
	}
	if r.Eventos == nil {
		return nil, &ErrorCatalogo{Status: http.StatusOK, Codigo: CodigoRespuestaInvalida, Mensaje: `falta el campo "eventos"`}
	}

	eventos := make([]resumen.Evento, 0, len(*r.Eventos))
	for _, e := range *r.Eventos {
		fecha, err := time.Parse(time.RFC3339Nano, e.Fecha)
		if err != nil {
			return nil, &ErrorCatalogo{Status: http.StatusOK, Codigo: CodigoRespuestaInvalida,
				Mensaje: fmt.Sprintf("fecha inválida en el evento %q: %q", e.ID, e.Fecha), Causa: err}
		}
		eventos = append(eventos, resumen.Evento{ID: e.ID, Fecha: fecha, Estado: e.Estado})
	}
	return eventos, nil
}
