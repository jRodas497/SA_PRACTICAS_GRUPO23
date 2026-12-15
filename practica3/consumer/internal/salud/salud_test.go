package salud

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/ledger"
)

func pedir(t *testing.T, h http.Handler, ruta string) (int, map[string]any) {
	t.Helper()
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, ruta, nil))
	var cuerpo map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &cuerpo)
	return rec.Code, cuerpo
}

func TestListoDespuesDeArrancar(t *testing.T) {
	s := Nuevo(0, func() any { return map[string]any{"grupo": "pagos"} })
	if c, _ := pedir(t, s.Handler(), "/salud/vivo"); c != http.StatusOK {
		t.Errorf("/salud/vivo = %d", c)
	}
	// /healthz es la ruta de las sondas de infra/apps/consumidor-pagos.yaml
	for _, ruta := range []string{"/healthz", "/salud/listo"} {
		if c, _ := pedir(t, s.Handler(), ruta); c != http.StatusServiceUnavailable {
			t.Errorf("%s antes de arrancar = %d; debe ser 503", ruta, c)
		}
	}
	s.MarcarListo()
	for _, ruta := range []string{"/healthz", "/salud/listo"} {
		if c, e := pedir(t, s.Handler(), ruta); c != http.StatusOK || e["estado"] != "listo" {
			t.Errorf("%s = %d %v", ruta, c, e)
		}
	}
	if c, e := pedir(t, s.Handler(), "/estado"); c != http.StatusOK || e["grupo"] != "pagos" {
		t.Errorf("/estado = %d %v", c, e)
	}
}

func TestConsultasDelRegistro(t *testing.T) {
	ctx := context.Background()
	led, err := ledger.Abrir(ctx, filepath.Join(t.TempDir(), "ledger.db"), 200*time.Millisecond, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer led.Close()
	clave := "salud-clave-0001"
	o := eventos.OrdenCreada{OrdenID: eventos.OrdenIDPara(clave), EventoID: "E", Asiento: "A", Monto: 10,
		Moneda: "GTQ", IdempotencyKey: clave, Fecha: "2026-12-13T18:00:00.000Z"}
	_, err = led.IntentarCobro(ctx, o, o.Huella(), ledger.Origen{}, 3,
		func(context.Context, int) (ledger.ResultadoCobro, error) {
			return ledger.ResultadoCobro{Estado: eventos.PagoAprobado}, nil
		})
	if err != nil {
		t.Fatal(err)
	}

	s := Nuevo(0, func() any { return nil })
	s.ConsultasCobros(led)

	for _, ruta := range []string{"/cobros/orden?clave=" + clave, "/cobros/orden?ordenId=" + o.OrdenID} {
		c, r := pedir(t, s.Handler(), ruta)
		if c != http.StatusOK || r["cobros"] != float64(1) || r["idempotencyKey"] != clave || r["ordenId"] != o.OrdenID {
			t.Errorf("%s = %d %v", ruta, c, r)
		}
	}
	if c, _ := pedir(t, s.Handler(), "/cobros/orden"); c != http.StatusBadRequest {
		t.Errorf("sin clave ni ordenId = %d", c)
	}
	if c, r := pedir(t, s.Handler(), "/cobros/resumen"); c != http.StatusOK || r["cobros"] != float64(1) ||
		r["sinPublicar"] != float64(1) {
		t.Errorf("/cobros/resumen = %d %v", c, r)
	}
	rec := httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/cobros?limite=5", nil))
	var lista []ledger.Cobro
	if err := json.Unmarshal(rec.Body.Bytes(), &lista); err != nil || len(lista) != 1 {
		t.Errorf("/cobros = %s %v", rec.Body.String(), err)
	}
}
