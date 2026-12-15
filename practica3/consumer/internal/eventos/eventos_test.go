package eventos

import (
	"errors"
	"regexp"
	"strings"
	"testing"
	"time"
)

// ordenValida es la orden del fixture schemas/fixtures/orden-creada-v1.json
func ordenValida() OrdenCreada {
	return OrdenCreada{
		OrdenID:        "32b724c4-6d8c-34c2-9956-92d58b8418ff",
		EventoID:       "EVT-ESTADIO-0001",
		Asiento:        "NORTE-F05-12",
		Monto:          35000,
		Moneda:         "GTQ",
		IdempotencyKey: "idem-fixture-0001",
		Fecha:          "2026-12-13T18:00:00.000Z",
	}
}

func TestOrdenIDParaCoincideConLosFixturesDelProductor(t *testing.T) {
	casos := map[string]string{
		"idem-fixture-0001": "32b724c4-6d8c-34c2-9956-92d58b8418ff",
		"idem-fixture-0002": "9653e098-6060-32fc-ba6d-9e06276ecedc",
	}
	for clave, esperado := range casos {
		if got := OrdenIDPara(clave); got != esperado {
			t.Errorf("OrdenIDPara(%q) = %s, se esperaba %s", clave, got, esperado)
		}
	}
}

func TestOrdenIDParaEsUUIDv3(t *testing.T) {
	re := regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-3[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)
	for _, clave := range []string{"abcdefgh", "orden_12345678", strings.Repeat("x", 128)} {
		if id := OrdenIDPara(clave); !re.MatchString(id) {
			t.Errorf("OrdenIDPara(%q) = %s no es un UUID versión 3, variante IETF", clave, id)
		}
	}
}

func TestValidarAceptaElFixture(t *testing.T) {
	if err := ordenValida().Validar(); err != nil {
		t.Fatalf("el fixture v1 debería ser válido: %v", err)
	}
}

func TestValidarRechazaYListaCadaCampo(t *testing.T) {
	casos := map[string]struct {
		cambiar func(*OrdenCreada)
		campo   string
	}{
		"clave corta":         {func(o *OrdenCreada) { o.IdempotencyKey = "corta" }, "idempotencyKey"},
		"clave con espacios":  {func(o *OrdenCreada) { o.IdempotencyKey = "con espacios 1" }, "idempotencyKey"},
		"ordenId no derivado": {func(o *OrdenCreada) { o.OrdenID = "00000000-0000-3000-8000-000000000000" }, "ordenId"},
		"eventoId vacío":      {func(o *OrdenCreada) { o.EventoID = " " }, "eventoId"},
		"asiento vacío":       {func(o *OrdenCreada) { o.Asiento = "" }, "asiento"},
		"monto cero":          {func(o *OrdenCreada) { o.Monto = 0 }, "monto"},
		"monto negativo":      {func(o *OrdenCreada) { o.Monto = -5 }, "monto"},
		"moneda minúscula":    {func(o *OrdenCreada) { o.Moneda = "gtq" }, "moneda"},
		"fecha vacía":         {func(o *OrdenCreada) { o.Fecha = "" }, "fecha"},
	}
	for nombre, c := range casos {
		t.Run(nombre, func(t *testing.T) {
			o := ordenValida()
			c.cambiar(&o)
			err := o.Validar()
			if !errors.Is(err, ErrOrdenInvalida) {
				t.Fatalf("se esperaba ErrOrdenInvalida, se obtuvo %v", err)
			}
			if !strings.Contains(err.Error(), c.campo+":") {
				t.Errorf("el error %q no nombra el campo %s", err, c.campo)
			}
		})
	}
}

func TestHuellaIgnoraFechaPeroNoLosDatosDelCobro(t *testing.T) {
	base := ordenValida()
	otraFecha := base
	otraFecha.Fecha = "2026-12-14T00:00:00.000Z"
	if base.Huella() != otraFecha.Huella() {
		t.Error("la fecha no debe cambiar la huella: cambia en cada reintento del productor")
	}
	for nombre, cambiar := range map[string]func(*OrdenCreada){
		"monto":    func(o *OrdenCreada) { o.Monto++ },
		"moneda":   func(o *OrdenCreada) { o.Moneda = "USD" },
		"asiento":  func(o *OrdenCreada) { o.Asiento = "SUR-F01-01" },
		"eventoId": func(o *OrdenCreada) { o.EventoID = "EVT-OTRO" },
	} {
		o := base
		cambiar(&o)
		if o.Huella() == base.Huella() {
			t.Errorf("cambiar %s debe cambiar la huella", nombre)
		}
	}
}

func TestHuellaSeparaLosCampos(t *testing.T) {
	a, b := ordenValida(), ordenValida()
	a.EventoID, a.Asiento = "AB", "C"
	b.EventoID, b.Asiento = "A", "BC"
	if a.Huella() == b.Huella() {
		t.Error(`"AB"+"C" y "A"+"BC" deben dar huellas distintas`)
	}
}

func TestNuevoPagoID(t *testing.T) {
	re := regexp.MustCompile(`^pago-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)
	a, b := NuevoPagoID(), NuevoPagoID()
	if !re.MatchString(a) {
		t.Errorf("%s no es pago- + UUID v4", a)
	}
	if a == b {
		t.Error("dos pagoId seguidos no deben repetirse")
	}
}

func TestFechaISO(t *testing.T) {
	zona := time.FixedZone("GT", -6*3600)
	f := time.Date(2026, 12, 13, 12, 0, 0, 1_250_000, zona)
	if got := FechaISO(f); got != "2026-12-13T18:00:00.001Z" {
		t.Errorf("FechaISO = %s", got)
	}
}
