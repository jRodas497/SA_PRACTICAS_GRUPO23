// reporte expone el endpoint que genera el resumen de eventos por fecha
package reporte

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"ticketera/reportes/internal/catalogo"
	"ticketera/reportes/internal/resumen"
	"ticketera/reportes/internal/servidor"
	"ticketera/reportes/internal/token"
)

// FuenteEventos es de donde salen los eventos; en producción es el cliente de Catálogo
type FuenteEventos interface {
	ListarEventos(ctx context.Context) ([]resumen.Evento, error)
}

// Handler atiende GET /reportes/eventos-por-fecha
type Handler struct {
	fuente           FuenteEventos
	zona             *time.Location
	solicitudesToken func() int64
	ahora            func() time.Time
	log              *slog.Logger
}

// respuestaError es el cuerpo de error de Reportes: el formato de Catálogo más de dónde vino la falla
type respuestaError struct {
	Codigo       string `json:"codigo"`
	Mensaje      string `json:"mensaje"`
	Origen       string `json:"origen,omitempty"`
	StatusOrigen int    `json:"statusOrigen,omitempty"`
}

// Nuevo recibe la fuente de eventos, la zona horaria y el contador de solicitudes de token
func Nuevo(fuente FuenteEventos, zona *time.Location, solicitudesToken func() int64, log *slog.Logger) *Handler {
	if log == nil {
		log = slog.New(slog.NewTextHandler(io.Discard, nil))
	}
	if solicitudesToken == nil {
		solicitudesToken = func() int64 { return 0 }
	}
	return &Handler{
		fuente:           fuente,
		zona:             zona,
		solicitudesToken: solicitudesToken,
		ahora:            time.Now,
		log:              log.With("componente", "reporte"),
	}
}

// ServeHTTP consulta Catálogo, arma el resumen y responde JSON, o un error claro si algo falló
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	inicio := time.Now()

	eventos, err := h.fuente.ListarEventos(r.Context())
	if err == nil {
		var res resumen.Resumen
		res, err = resumen.PorFecha(eventos, h.zona, h.ahora())
		if err == nil {
			w.Header().Set("X-Solicitudes-Token", strconv.FormatInt(h.solicitudesToken(), 10))
			h.log.Info("reporte generado",
				"eventos", res.TotalEventos, "dias", len(res.Resumen), "latencia_ms", time.Since(inicio).Milliseconds())
			servidor.EscribirJSON(w, http.StatusOK, res)
			return
		}
	}

	status, cuerpo := traducirError(err)
	h.log.Error("no se pudo generar el reporte",
		"status", status, "codigo", cuerpo.Codigo, "origen", cuerpo.Origen,
		"status_origen", cuerpo.StatusOrigen, "detalle", cuerpo.Mensaje, "latencia_ms", time.Since(inicio).Milliseconds())
	w.Header().Set("X-Solicitudes-Token", strconv.FormatInt(h.solicitudesToken(), 10))
	servidor.EscribirJSON(w, status, cuerpo)
}

// traducirError convierte el error de Keycloak, Catálogo o del resumen en status y cuerpo de Reportes.
// Como Reportes actúa de intermediario, las fallas del servicio de arriba salen como 502, 503 o 504
func traducirError(err error) (int, respuestaError) {
	var et *token.ErrorToken
	var ec *catalogo.ErrorCatalogo

	switch {
	case errors.As(err, &et):
		cuerpo := respuestaError{Origen: "keycloak", StatusOrigen: et.Status}
		switch {
		case errors.Is(err, context.DeadlineExceeded):
			cuerpo.Codigo, cuerpo.Mensaje = "DEADLINE_EXCEEDED", "keycloak no respondió a tiempo"
			return http.StatusGatewayTimeout, cuerpo
		case et.Codigo == token.CodigoNoDisponible:
			cuerpo.Codigo, cuerpo.Mensaje = "IDENTIDAD_NO_DISPONIBLE", "no se pudo contactar a keycloak"
			return http.StatusServiceUnavailable, cuerpo
		default:
			cuerpo.Codigo = "TOKEN_SERVICIO_RECHAZADO"
			cuerpo.Mensaje = "keycloak rechazó la solicitud de token del servicio: " + et.Codigo
			if et.Descripcion != "" {
				cuerpo.Mensaje += " (" + et.Descripcion + ")"
			}
			return http.StatusBadGateway, cuerpo
		}

	case errors.As(err, &ec):
		cuerpo := respuestaError{Origen: "catalogo", StatusOrigen: ec.Status, Mensaje: ec.Mensaje}
		switch ec.Codigo {
		case catalogo.CodigoNoAutenticado:
			cuerpo.Codigo = "CATALOGO_UNAUTHENTICATED"
			cuerpo.Mensaje = prefijo("catálogo no aceptó el token del servicio", ec.Mensaje)
			return http.StatusBadGateway, cuerpo
		case catalogo.CodigoPermisoDenegado:
			cuerpo.Codigo = "CATALOGO_PERMISSION_DENIED"
			cuerpo.Mensaje = prefijo("la cuenta de servicio no tiene un rol permitido para ListarEventos", ec.Mensaje)
			return http.StatusBadGateway, cuerpo
		case catalogo.CodigoPlazoAgotado:
			cuerpo.Codigo = "DEADLINE_EXCEEDED"
			cuerpo.Mensaje = prefijo("se agotó el plazo de la consulta a catálogo", ec.Mensaje)
			return http.StatusGatewayTimeout, cuerpo
		case catalogo.CodigoRespuestaInvalida:
			cuerpo.Codigo = catalogo.CodigoRespuestaInvalida
			cuerpo.Mensaje = prefijo("catálogo respondió con datos que no se pueden leer", ec.Mensaje)
			return http.StatusBadGateway, cuerpo
		case catalogo.CodigoNoDisponible, "UNAVAILABLE":
			cuerpo.Codigo = "CATALOGO_NO_DISPONIBLE"
			cuerpo.Mensaje = prefijo("catálogo no está disponible", ec.Mensaje)
			return http.StatusServiceUnavailable, cuerpo
		default:
			cuerpo.Codigo = "ERROR_CATALOGO"
			cuerpo.Mensaje = prefijo("catálogo respondió con error "+ec.Codigo, ec.Mensaje)
			return http.StatusBadGateway, cuerpo
		}

	case errors.Is(err, resumen.ErrDatoInvalido):
		return http.StatusBadGateway, respuestaError{Codigo: catalogo.CodigoRespuestaInvalida, Mensaje: err.Error(), Origen: "catalogo"}

	case errors.Is(err, context.Canceled):
		return http.StatusServiceUnavailable, respuestaError{Codigo: "CANCELADO", Mensaje: "la petición fue cancelada", Origen: "reportes"}

	default:
		return http.StatusInternalServerError, respuestaError{Codigo: "INTERNAL", Mensaje: "error interno", Origen: "reportes"}
	}
}

// prefijo junta una explicación propia con el detalle que mandó el otro servicio, si hay
func prefijo(explicacion, detalle string) string {
	if detalle == "" {
		return explicacion
	}
	return explicacion + ": " + detalle
}
