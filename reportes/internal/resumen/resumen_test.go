package resumen

import (
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"
)

// guatemala carga la zona horaria que se usa en las pruebas del reporte
func guatemala(t *testing.T) *time.Location {
	t.Helper()
	loc, err := time.LoadLocation("America/Guatemala")
	if err != nil {
		t.Fatal(err)
	}
	return loc
}

// utc arma una fecha en UTC a partir de texto RFC 3339, como la manda Catálogo
func utc(t *testing.T, s string) time.Time {
	t.Helper()
	f, err := time.Parse(time.RFC3339Nano, s)
	if err != nil {
		t.Fatal(err)
	}
	return f
}

// TestListaVaciaEsResumenVacio revisa que sin eventos el resumen salga vacío y no sea error
func TestListaVaciaEsResumenVacio(t *testing.T) {
	r, err := PorFecha(nil, guatemala(t), time.Now())
	if err != nil {
		t.Fatalf("no esperaba error: %v", err)
	}
	if r.TotalEventos != 0 || len(r.Resumen) != 0 {
		t.Errorf("resumen = %+v", r)
	}

	// aquí se revisa que en JSON salga [] y no null
	datos, _ := json.Marshal(r)
	if !strings.Contains(string(datos), `"resumen":[]`) {
		t.Errorf("json = %s", datos)
	}
}

// TestAgrupaPorFechaYEstado revisa varias fechas, el orden y los conteos por estado
func TestAgrupaPorFechaYEstado(t *testing.T) {
	eventos := []Evento{
		{ID: "c", Fecha: utc(t, "2026-12-07T02:00:00Z"), Estado: EstadoActivo},        // 6 dic 20:00 GT
		{ID: "a", Fecha: utc(t, "2026-12-05T18:00:00Z"), Estado: EstadoActivo},        // 5 dic 12:00 GT
		{ID: "b", Fecha: utc(t, "2026-12-05T20:00:00Z"), Estado: EstadoCancelado},     // 5 dic 14:00 GT
		{ID: "d", Fecha: utc(t, "2026-12-06T15:30:00.123456Z"), Estado: EstadoActivo}, // 6 dic 09:30 GT
	}

	r, err := PorFecha(eventos, guatemala(t), utc(t, "2026-12-04T20:00:00Z"))
	if err != nil {
		t.Fatal(err)
	}

	esperado := []Dia{
		{Fecha: "2026-12-05", TotalEventos: 2, Activos: 1, Cancelados: 1},
		{Fecha: "2026-12-06", TotalEventos: 2, Activos: 2, Cancelados: 0},
	}
	if !reflect.DeepEqual(r.Resumen, esperado) {
		t.Errorf("resumen = %+v", r.Resumen)
	}
	if r.TotalEventos != 4 || r.ZonaHoraria != "America/Guatemala" {
		t.Errorf("cabecera = %+v", r)
	}
	if r.GeneradoEn != "2026-12-04T14:00:00-06:00" {
		t.Errorf("generadoEn = %q", r.GeneradoEn)
	}
}

// TestAlrededorDeMedianoche revisa el caso más delicado: el día cambia según la zona
func TestAlrededorDeMedianoche(t *testing.T) {
	eventos := []Evento{
		// 23:59 del 4 en Guatemala, pero ya es 5 en UTC
		{ID: "antes", Fecha: utc(t, "2026-12-05T05:59:59Z"), Estado: EstadoActivo},
		// 00:00 del 5 en Guatemala
		{ID: "justo", Fecha: utc(t, "2026-12-05T06:00:00Z"), Estado: EstadoActivo},
		// el ejemplo de Catálogo: 00:30 UTC del 5 es 18:30 del 4 en Guatemala
		{ID: "ejemplo", Fecha: utc(t, "2026-12-05T00:30:00Z"), Estado: EstadoActivo},
	}

	r, err := PorFecha(eventos, guatemala(t), time.Now())
	if err != nil {
		t.Fatal(err)
	}
	esperado := []Dia{
		{Fecha: "2026-12-04", TotalEventos: 2, Activos: 2},
		{Fecha: "2026-12-05", TotalEventos: 1, Activos: 1},
	}
	if !reflect.DeepEqual(r.Resumen, esperado) {
		t.Errorf("resumen = %+v", r.Resumen)
	}

	// aquí se revisa con UTC el mismo conjunto tiene que caer todo el 5
	rUTC, _ := PorFecha(eventos, time.UTC, time.Now())
	if len(rUTC.Resumen) != 1 || rUTC.Resumen[0].Fecha != "2026-12-05" {
		t.Errorf("en UTC = %+v", rUTC.Resumen)
	}
}

// TestDatosInvalidosDanError revisa que un evento roto no se esconda dentro del resumen
func TestDatosInvalidosDanError(t *testing.T) {
	casos := map[string]Evento{
		"sin fecha":          {ID: "x", Estado: EstadoActivo},
		"estado desconocido": {ID: "y", Fecha: utc(t, "2026-12-05T00:00:00Z"), Estado: "ESTADO_EVENTO_NO_ESPECIFICADO"},
	}
	for nombre, e := range casos {
		t.Run(nombre, func(t *testing.T) {
			_, err := PorFecha([]Evento{e}, guatemala(t), time.Now())
			if !errors.Is(err, ErrDatoInvalido) {
				t.Fatalf("esperaba ErrDatoInvalido, vino %v", err)
			}
		})
	}
}
