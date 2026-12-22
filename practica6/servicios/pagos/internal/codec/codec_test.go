package codec

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/registro"
)

// dirEsquemas es la carpeta schemas/ de la práctica: los fixtures y los .avsc se leen de ahí, sin copias
const dirEsquemas = "../../../../schemas"

// Ids que asigna el Registry falso de estas pruebas; en el clúster los asigna Apicurio
const (
	idV1           = 11
	idV2           = 12
	idIncompatible = 13
	idPago         = 21
	idDLQ          = 31
)

type registroFalso struct {
	porID      map[int]string
	porSubject map[string]int
	caido      error
	pedidos    int
}

func (r *registroFalso) EsquemaPorID(_ context.Context, id int) (string, error) {
	r.pedidos++
	if r.caido != nil {
		return "", r.caido
	}
	if s, ok := r.porID[id]; ok {
		return s, nil
	}
	return "", registro.ErrNoEncontrado
}

func (r *registroFalso) IDDeEsquema(_ context.Context, subject, _ string) (int, error) {
	if r.caido != nil {
		return 0, r.caido
	}
	if id, ok := r.porSubject[subject]; ok {
		return id, nil
	}
	return 0, registro.ErrNoEncontrado
}

func leer(t *testing.T, ruta string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dirEsquemas, ruta))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func preparar(t *testing.T) (*Codec, *registroFalso) {
	t.Helper()
	esq, err := CargarEsquemas(dirEsquemas)
	if err != nil {
		t.Fatal(err)
	}
	reg := &registroFalso{
		porID: map[int]string{
			idV1:           string(leer(t, "OrdenCreada-v1.avsc")),
			idV2:           string(leer(t, "OrdenCreada-v2.avsc")),
			idIncompatible: string(leer(t, "incompatible/OrdenCreada-monto-string.avsc")),
		},
		porSubject: map[string]int{"pagos.procesados-value": idPago, "ordenes.dlq-value": idDLQ},
	}
	return Nuevo(reg, esq, "pagos.procesados-value", "ordenes.dlq-value"), reg
}

func TestLeeElFixtureV1(t *testing.T) {
	c, _ := preparar(t)
	o, err := c.DecodificarOrden(context.Background(), Enmarcar(idV1, leer(t, "fixtures/orden-creada-v1.bin")))
	if err != nil {
		t.Fatal(err)
	}
	esperado := eventos.OrdenCreada{
		OrdenID: "32b724c4-6d8c-34c2-9956-92d58b8418ff", EventoID: "EVT-ESTADIO-0001", Asiento: "NORTE-F05-12",
		Monto: 35000, Moneda: "GTQ", IdempotencyKey: "idem-fixture-0001", Fecha: "2026-12-13T18:00:00.000Z",
	}
	if o != esperado {
		t.Errorf("v1 leído = %+v", o)
	}
}

// Prueba cruzada de schemas/README.md: lo escrito con v2 se lee con el lector v1 y metodoPago se descarta
func TestLeeElFixtureV2ConElLectorV1(t *testing.T) {
	c, _ := preparar(t)
	o, err := c.DecodificarOrden(context.Background(), Enmarcar(idV2, leer(t, "fixtures/orden-creada-v2.bin")))
	if err != nil {
		t.Fatal(err)
	}
	esperado := eventos.OrdenCreada{
		OrdenID: "9653e098-6060-32fc-ba6d-9e06276ecedc", EventoID: "EVT-ESTADIO-0001", Asiento: "NORTE-F05-13",
		Monto: 35000, Moneda: "GTQ", IdempotencyKey: "idem-fixture-0002", Fecha: "2026-12-13T18:05:00.000Z",
	}
	if o != esperado {
		t.Errorf("v2 leído con v1 = %+v", o)
	}
	if err := o.Validar(); err != nil {
		t.Errorf("la orden v2 leída con v1 debe ser válida: %v", err)
	}
}

func TestGuardaElLectorResueltoPorID(t *testing.T) {
	c, reg := preparar(t)
	msg := Enmarcar(idV1, leer(t, "fixtures/orden-creada-v1.bin"))
	for range 3 {
		if _, err := c.DecodificarOrden(context.Background(), msg); err != nil {
			t.Fatal(err)
		}
	}
	if reg.pedidos != 1 {
		t.Errorf("el esquema id %d se pidió %d veces al Registry; debe pedirse una", idV1, reg.pedidos)
	}
}

func TestEscribeLosMismosBytesQueLosFixtures(t *testing.T) {
	c, _ := preparar(t)
	ctx := context.Background()

	pago, err := c.CodificarPago(ctx, eventos.PagoProcesado{
		OrdenID: "32b724c4-6d8c-34c2-9956-92d58b8418ff", IdempotencyKey: "idem-fixture-0001",
		PagoID: "pago-fixture-0001", Estado: eventos.PagoAprobado, Monto: 35000, Moneda: "GTQ",
		Fecha: "2026-12-13T18:00:01.250Z",
	})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(pago, Enmarcar(idPago, leer(t, "fixtures/pago-procesado.bin"))) {
		t.Error("PagoProcesado no coincide con fixtures/pago-procesado.bin")
	}

	orden1, clave1 := "32b724c4-6d8c-34c2-9956-92d58b8418ff", "idem-fixture-0001"
	cobro, err := c.CodificarDLQ(ctx, eventos.OrdenDLQ{
		OrdenID: &orden1, IdempotencyKey: &clave1, TopicoOrigen: "ordenes.creadas", ParticionOrigen: 1,
		OffsetOrigen: 42, GrupoConsumidor: "pagos", TipoError: eventos.ErrorCobroFallido,
		Error: "cobro simulado falló 3 veces seguidas", Intentos: 3, Fecha: "2026-12-13T18:00:05.000Z",
	})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(cobro, Enmarcar(idDLQ, leer(t, "fixtures/orden-dlq-cobro.bin"))) {
		t.Error("OrdenDLQ no coincide con fixtures/orden-dlq-cobro.bin")
	}

	orden2 := "9653e098-6060-32fc-ba6d-9e06276ecedc"
	deser, err := c.CodificarDLQ(ctx, eventos.OrdenDLQ{
		OrdenID: &orden2, TopicoOrigen: "ordenes.creadas", ParticionOrigen: 2, OffsetOrigen: 7,
		GrupoConsumidor: "pagos", TipoError: eventos.ErrorDeserializacion,
		Error: "primer byte 0x7b en lugar del magic byte 0x00: JSON sin esquema", Intentos: 1,
		Fecha: "2026-12-13T18:06:00.000Z", PayloadOriginal: []byte(`{"ordenId":1}`),
	})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(deser, Enmarcar(idDLQ, leer(t, "fixtures/orden-dlq-deserializacion.bin"))) {
		t.Error("OrdenDLQ no coincide con fixtures/orden-dlq-deserializacion.bin")
	}
}

func TestMensajesQueVanALaDLQ(t *testing.T) {
	c, _ := preparar(t)
	casos := map[string]struct {
		valor   []byte
		mensaje string
	}{
		"vacío":            {nil, "mensaje vacío"},
		"JSON sin esquema": {[]byte(`{"ordenId":1}`), "primer byte 0x7b en lugar del magic byte 0x00: JSON sin esquema"},
		"cabecera corta":   {[]byte{0, 0, 0}, "cabecera"},
		"id desconocido":   {Enmarcar(999, leer(t, "fixtures/orden-creada-v1.bin")), "no existe en el Registry"},
		"incompatible":     {Enmarcar(idIncompatible, leer(t, "fixtures/orden-creada-v1.bin")), "no se puede leer con OrdenCreada v1"},
		"cuerpo truncado":  {Enmarcar(idV1, leer(t, "fixtures/orden-creada-v1.bin")[:10]), "cuerpo Avro inválido"},
	}
	for nombre, caso := range casos {
		t.Run(nombre, func(t *testing.T) {
			_, err := c.DecodificarOrden(context.Background(), caso.valor)
			if !EsDeserializacion(err) {
				t.Fatalf("se esperaba un error de deserialización, se obtuvo %v", err)
			}
			if !strings.Contains(err.Error(), caso.mensaje) {
				t.Errorf("el error %q no contiene %q", err, caso.mensaje)
			}
		})
	}
}

func TestRegistryCaidoEsTransitorio(t *testing.T) {
	c, reg := preparar(t)
	reg.caido = errors.New("dial tcp: connection refused")
	_, err := c.DecodificarOrden(context.Background(), Enmarcar(idV1, leer(t, "fixtures/orden-creada-v1.bin")))
	if err == nil || EsDeserializacion(err) {
		t.Fatalf("con el Registry caído el error debe ser transitorio (reintentar, no DLQ): %v", err)
	}
}

func TestPrepararFallaSiLaInstalacionNoRegistroLasSalidas(t *testing.T) {
	c, reg := preparar(t)
	delete(reg.porSubject, "ordenes.dlq-value")
	err := c.Preparar(context.Background())
	if !errors.Is(err, registro.ErrNoEncontrado) || !strings.Contains(err.Error(), "ordenes.dlq-value") {
		t.Errorf("Preparar = %v", err)
	}
}

func TestEnmarcarYDesenmarcar(t *testing.T) {
	b := Enmarcar(0x01020304, []byte{9, 8})
	if !bytes.Equal(b, []byte{0, 1, 2, 3, 4, 9, 8}) {
		t.Fatalf("Enmarcar = %v", b)
	}
	id, cuerpo, err := Desenmarcar(b)
	if err != nil || id != 0x01020304 || !bytes.Equal(cuerpo, []byte{9, 8}) {
		t.Errorf("Desenmarcar = %d %v %v", id, cuerpo, err)
	}
}
