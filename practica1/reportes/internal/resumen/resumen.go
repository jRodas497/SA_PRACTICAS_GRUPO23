// este package arma el resumen de eventos por fecha a partir de lo que devuelve Catálogo
package resumen

import (
	"errors"
	"fmt"
	"sort"
	"time"
)

// Estados que maneja Catálogo en HTTP
const (
	EstadoActivo    = "ACTIVO"
	EstadoCancelado = "CANCELADO"
)

// formatoDia es la fecha calendario sin hora, ej: 2026-12-04
const formatoDia = "2006-01-02"

// ErrDatoInvalido indica que un evento de Catálogo venía con datos que no se pueden resumir
var ErrDatoInvalido = errors.New("evento con datos invalidos")

// Evento es lo mínimo que necesita el resumen. No depende de cómo llegó (JSON, proto, etc.)
type Evento struct {
	ID     string
	Fecha  time.Time
	Estado string
}

// Dia es una fila del resumen: cuántos eventos caen en una fecha calendario.
type Dia struct {
	Fecha        string `json:"fecha"`
	TotalEventos int    `json:"totalEventos"`
	Activos      int    `json:"activos"`
	Cancelados   int    `json:"cancelados"`
}

// Resumen es la respuesta completa del reporte.
type Resumen struct {
	ZonaHoraria  string `json:"zonaHoraria"`
	GeneradoEn   string `json:"generadoEn"`
	TotalEventos int    `json:"totalEventos"`
	Resumen      []Dia  `json:"resumen"`
}

// PorFecha recibe los eventos, la zona horaria y el momento de generación, y devuelve los eventos agrupados por fecha calendario en esa zona, ordenados de la más antigua a la más nueva.
// Si un evento viene sin fecha o con un estado desconocido devuelve error en vez de un resumen engañoso.
func PorFecha(eventos []Evento, zona *time.Location, generadoEn time.Time) (Resumen, error) {
	if zona == nil {
		return Resumen{}, errors.New("zona horaria no configurada")
	}

	// aquí se usa un mapa por fecha para ir sumando, ya después se pasa a una lista ordenada
	porDia := make(map[string]*Dia)
	for _, e := range eventos {
		if e.Fecha.IsZero() {
			return Resumen{}, fmt.Errorf("%w: el evento %q no trae fecha", ErrDatoInvalido, e.ID)
		}

		// aquí se convierte de UTC a la zona configurada antes de sacar el día, porque un evento a las 00:30 UTC todavía es el día anterior en Guatemala
		dia := e.Fecha.In(zona).Format(formatoDia)
		d, ok := porDia[dia]
		if !ok {
			d = &Dia{Fecha: dia}
			porDia[dia] = d
		}

		switch e.Estado {
		case EstadoActivo:
			d.Activos++
		case EstadoCancelado:
			d.Cancelados++
		default:
			return Resumen{}, fmt.Errorf("%w: el evento %q trae estado desconocido %q", ErrDatoInvalido, e.ID, e.Estado)
		}
		d.TotalEventos++
	}

	// aquí se inicia la lista vacía para que el JSON salga [] y no null cuando no hay eventos
	dias := make([]Dia, 0, len(porDia))
	for _, d := range porDia {
		dias = append(dias, *d)
	}
	// aquí se ordena la lista por fecha, porque el formato AAAA-MM-DD se ordena bien como texto, solo se comparan los strings
	sort.Slice(dias, func(i, j int) bool { return dias[i].Fecha < dias[j].Fecha })

	return Resumen{
		ZonaHoraria:  zona.String(),
		GeneradoEn:   generadoEn.In(zona).Format(time.RFC3339),
		TotalEventos: len(eventos),
		Resumen:      dias,
	}, nil
}
