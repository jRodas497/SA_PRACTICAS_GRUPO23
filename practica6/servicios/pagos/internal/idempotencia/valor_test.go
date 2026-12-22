package idempotencia

import (
	"testing"
	"time"
)

// Las operaciones contra Redis (SET NX EX, scripts Lua del lease y de Finalizar) se prueban contra el Redis
// del clúster con practica3/scripts/test-duplicates.sh. Aquí se prueba lo que no necesita servidor

func TestTextoYParsearSonInversos(t *testing.T) {
	v := Valor{Estado: Completado, OrdenID: "32b724c4-6d8c-34c2-9956-92d58b8418ff", Huella: "abc123"}
	got, err := ParsearValor(v.Texto())
	if err != nil {
		t.Fatal(err)
	}
	if got != v {
		t.Errorf("ParsearValor(Texto()) = %+v, se esperaba %+v", got, v)
	}
	if v.Texto() != "COMPLETADO|32b724c4-6d8c-34c2-9956-92d58b8418ff|abc123" {
		t.Errorf("formato en Redis = %q", v.Texto())
	}
}

func TestParsearRechazaValoresAjenos(t *testing.T) {
	for _, s := range []string{"", "1", "COMPLETADO|solo-orden", "PAGADO|orden|huella"} {
		if _, err := ParsearValor(s); err == nil {
			t.Errorf("ParsearValor(%q) debía fallar", s)
		}
	}
}

func TestMismaOrdenIgnoraElEstado(t *testing.T) {
	a := Valor{Estado: EnProceso, OrdenID: "o", Huella: "h"}
	b := Valor{Estado: Completado, OrdenID: "o", Huella: "h"}
	if !a.MismaOrden(b) {
		t.Error("el estado no debe importar")
	}
	b.Huella = "otra"
	if a.MismaOrden(b) {
		t.Error("una huella distinta es otra orden")
	}
}

func TestNombresYTTL(t *testing.T) {
	if ClaveRedis("k1") != "pagos:idempotency:k1" || ClaveLease("k1") != "pagos:lease:k1" {
		t.Errorf("nombres: %s %s", ClaveRedis("k1"), ClaveLease("k1"))
	}
	if TTLClave != 86400*time.Second {
		t.Errorf("el enunciado fija EX 86400; TTLClave = %s", TTLClave)
	}
}
