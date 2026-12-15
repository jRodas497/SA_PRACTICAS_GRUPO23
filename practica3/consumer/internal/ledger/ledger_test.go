package ledger

import (
	"context"
	"errors"
	"path/filepath"
	"testing"
	"time"

	"ticketera/pagos/internal/eventos"
)

var ctx = context.Background()

func abrir(t *testing.T) (*Ledger, string) {
	t.Helper()
	ruta := filepath.Join(t.TempDir(), "datos", "ledger.db")
	l, err := Abrir(ctx, ruta, 200*time.Millisecond, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	return l, ruta
}

func orden(clave string) eventos.OrdenCreada {
	return eventos.OrdenCreada{
		OrdenID: eventos.OrdenIDPara(clave), EventoID: "EVT-1", Asiento: "A-1", Monto: 35000, Moneda: "GTQ",
		IdempotencyKey: clave, Fecha: "2026-12-13T18:00:00.000Z",
	}
}

// cobrador cuenta cuántas veces se llamó y devuelve, en orden, los resultados dados (el último se repite)
type cobrador struct {
	llamadas   int
	resultados []ResultadoCobro
}

func (c *cobrador) cobrar(_ context.Context, intento int) (ResultadoCobro, error) {
	c.llamadas++
	if intento != c.llamadas {
		return ResultadoCobro{}, errors.New("el número de intento no sigue la cuenta del registro")
	}
	i := min(c.llamadas, len(c.resultados)) - 1
	return c.resultados[i], nil
}

func aprobado() ResultadoCobro { return ResultadoCobro{Estado: eventos.PagoAprobado} }
func falla() ResultadoCobro    { return ResultadoCobro{Falla: errors.New("falla técnica")} }

func TestCobraUnaSolaVez(t *testing.T) {
	l, _ := abrir(t)
	o := orden("clave-unica-0001")
	c := &cobrador{resultados: []ResultadoCobro{aprobado()}}

	r, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{Topico: "ordenes.creadas", Offset: 5}, 3, c.cobrar)
	if err != nil {
		t.Fatal(err)
	}
	if !r.Nuevo || r.Cobro == nil || r.Cobro.Publicado || r.Cobro.Intento != 1 || r.Cobro.Origen.Offset != 5 {
		t.Fatalf("primer intento = %+v", r)
	}
	pago := r.Cobro.PagoID

	for range 100 {
		r, err = l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar)
		if err != nil {
			t.Fatal(err)
		}
		if r.Nuevo || r.Cobro == nil || r.Cobro.PagoID != pago {
			t.Fatalf("un intento repetido debe devolver el mismo cobro: %+v", r)
		}
	}
	if c.llamadas != 1 {
		t.Errorf("la pasarela se llamó %d veces; debe ser 1", c.llamadas)
	}
	if n, _ := l.ContarCobros(ctx, o.IdempotencyKey, ""); n != 1 {
		t.Errorf("ContarCobros = %d", n)
	}
}

func TestElCobroSobreviveAlReinicio(t *testing.T) {
	l, ruta := abrir(t)
	o := orden("clave-reinicio-01")
	c := &cobrador{resultados: []ResultadoCobro{aprobado()}}
	r, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar)
	if err != nil {
		t.Fatal(err)
	}
	if err := l.Close(); err != nil {
		t.Fatal(err)
	}

	l2, err := Abrir(ctx, ruta, 200*time.Millisecond, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer l2.Close()
	s, err := l2.Consultar(ctx, o.IdempotencyKey, o.OrdenID)
	if err != nil || s.Cobro == nil || s.Cobro.PagoID != r.Cobro.PagoID || s.Cobro.Publicado {
		t.Fatalf("tras reabrir = %+v %v", s, err)
	}
	if err := l2.MarcarPublicado(ctx, o.OrdenID); err != nil {
		t.Fatal(err)
	}
	s, _ = l2.Consultar(ctx, o.IdempotencyKey, "")
	if s.Cobro == nil || !s.Cobro.Publicado || s.Cobro.FechaPublicado == nil {
		t.Errorf("MarcarPublicado no quedó: %+v", s.Cobro)
	}
}

func TestErrorDeLaPasarelaNoRegistraNada(t *testing.T) {
	l, _ := abrir(t)
	o := orden("clave-cancelada-1")
	_, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, func(context.Context, int) (ResultadoCobro, error) {
		return ResultadoCobro{}, context.Canceled
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("IntentarCobro = %v", err)
	}
	s, _ := l.Consultar(ctx, o.IdempotencyKey, o.OrdenID)
	if s.Cobro != nil || s.Fallos != nil {
		t.Errorf("una transacción deshecha no debe dejar rastro: %+v", s)
	}
}

func TestFallasCuentanYSeAgotan(t *testing.T) {
	l, _ := abrir(t)
	o := orden("falla-cobro-0001")
	c := &cobrador{resultados: []ResultadoCobro{falla()}}
	for i := 1; i <= 3; i++ {
		r, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar)
		if err != nil {
			t.Fatal(err)
		}
		if r.Falla == nil || r.Intentos != i || r.UltimoError != "falla técnica" {
			t.Fatalf("intento %d = %+v", i, r)
		}
	}
	r, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar)
	if err != nil || !r.Agotado || r.Intentos != 3 {
		t.Fatalf("tras 3 fallas = %+v %v", r, err)
	}
	if c.llamadas != 3 {
		t.Errorf("la pasarela se llamó %d veces", c.llamadas)
	}

	if err := l.MarcarEnDLQ(ctx, o.IdempotencyKey); err != nil {
		t.Fatal(err)
	}
	r, _ = l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar)
	if !r.EnDLQ {
		t.Errorf("una orden en la DLQ no se intenta: %+v", r)
	}
	res, _ := l.Resumir(ctx)
	if res.EnDLQ != 1 || res.Cobros != 0 {
		t.Errorf("Resumir = %+v", res)
	}
}

func TestApruebaDespuesDeFallar(t *testing.T) {
	l, _ := abrir(t)
	o := orden("falla-cobro-2-abc")
	c := &cobrador{resultados: []ResultadoCobro{falla(), falla(), aprobado()}}
	var r Intento
	for range 3 {
		var err error
		if r, err = l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar); err != nil {
			t.Fatal(err)
		}
	}
	if !r.Nuevo || r.Cobro.Intento != 3 || r.Intentos != 2 {
		t.Errorf("tercer intento = %+v", r)
	}
	res, _ := l.Resumir(ctx)
	if res.Cobros != 1 || res.Aprobados != 1 || res.SinPublicar != 1 || res.Reintentando != 0 {
		t.Errorf("Resumir = %+v", res)
	}
}

func TestConflictos(t *testing.T) {
	l, _ := abrir(t)
	o := orden("clave-conflicto-1")
	c := &cobrador{resultados: []ResultadoCobro{aprobado()}}
	if _, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar); err != nil {
		t.Fatal(err)
	}

	// Misma clave, otros datos
	distinta := o
	distinta.Monto = 1
	if _, err := l.IntentarCobro(ctx, distinta, distinta.Huella(), Origen{}, 3, c.cobrar); !errors.Is(err, ErrConflicto) {
		t.Errorf("misma clave con otro monto = %v", err)
	}
	s, _ := l.Consultar(ctx, o.IdempotencyKey, o.OrdenID)
	if s.Coincide(distinta.IdempotencyKey, distinta.OrdenID, distinta.Huella()) {
		t.Error("Coincide debe ser falso con otra huella")
	}

	// La clave apunta a un cobro y el ordenId a otro
	otra := orden("clave-conflicto-2")
	otroCobrador := &cobrador{resultados: []ResultadoCobro{aprobado()}}
	if _, err := l.IntentarCobro(ctx, otra, otra.Huella(), Origen{}, 3, otroCobrador.cobrar); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Consultar(ctx, o.IdempotencyKey, otra.OrdenID); !errors.Is(err, ErrConflicto) {
		t.Errorf("clave y ordenId de cobros distintos = %v", err)
	}
	if n, _ := l.ContarCobros(ctx, o.IdempotencyKey, otra.OrdenID); n != 2 {
		t.Errorf("ContarCobros debe mostrar los 2 cobros alcanzados, dio %d", n)
	}
}

func TestFailpointsSeActivanUnaVez(t *testing.T) {
	l, _ := abrir(t)
	if d, _ := l.FailpointDisparado(ctx, "k1", "despues-de-cobro"); d {
		t.Fatal("no debía estar disparado")
	}
	if err := l.RegistrarFailpoint(ctx, "k1", "despues-de-cobro"); err != nil {
		t.Fatal(err)
	}
	if d, _ := l.FailpointDisparado(ctx, "k1", "despues-de-cobro"); !d {
		t.Error("debía quedar disparado")
	}
	if d, _ := l.FailpointDisparado(ctx, "k1", "antes-de-commit"); d {
		t.Error("otro punto no está disparado")
	}
	_ = l.RegistrarFailpoint(ctx, "k10", "antes-de-commit") // "k1" es prefijo de "k10": no debe mezclarse
	fps, err := l.Failpoints(ctx, "k1")
	if err != nil || len(fps) != 1 || fps[0].Punto != "despues-de-cobro" {
		t.Errorf("Failpoints = %+v %v", fps, err)
	}
}

func TestUnSoloProcesoEscritor(t *testing.T) {
	_, ruta := abrir(t)
	c, cancelar := context.WithTimeout(ctx, 600*time.Millisecond)
	defer cancelar()
	avisos := 0
	if _, err := Abrir(c, ruta, 100*time.Millisecond, func() { avisos++ }); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("un segundo escritor debe esperar hasta que se cancele: %v", err)
	}
	if avisos == 0 {
		t.Error("debía avisar que espera")
	}
	if _, err := AbrirLectura(ruta); !errors.Is(err, ErrOcupado) {
		t.Errorf("la lectura directa con el consumidor corriendo debe dar ErrOcupado: %v", err)
	}
}

func TestListarDelMasReciente(t *testing.T) {
	l, _ := abrir(t)
	hora := time.Date(2026, 12, 13, 18, 0, 0, 0, time.UTC)
	l.reloj = func() time.Time { hora = hora.Add(time.Second); return hora }
	for _, clave := range []string{"clave-lista-0001", "clave-lista-0002", "clave-lista-0003"} {
		o := orden(clave)
		c := &cobrador{resultados: []ResultadoCobro{aprobado()}}
		if _, err := l.IntentarCobro(ctx, o, o.Huella(), Origen{}, 3, c.cobrar); err != nil {
			t.Fatal(err)
		}
	}
	cobros, err := l.Listar(ctx, 2)
	if err != nil || len(cobros) != 2 || cobros[0].IdempotencyKey != "clave-lista-0003" {
		t.Errorf("Listar = %+v %v", cobros, err)
	}
}
