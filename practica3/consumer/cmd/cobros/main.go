// cobros consulta el registro de cobros del consumidor sin modificarlo. Corre dentro del pod:
//
//	kubectl -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros orden --clave <idempotencyKey>
//
// Uso:
//
//	cobros [--url URL | --ledger RUTA] resumen
//	cobros [--url URL | --ledger RUTA] orden (--clave CLAVE | --orden-id ORDEN_ID)
//	cobros [--url URL | --ledger RUTA] listar [--limite N]
//
// Por defecto pregunta al consumidor que corre en el mismo pod (http://127.0.0.1:HEALTH_PORT), porque el
// consumidor tiene abierto el archivo del registro y nadie más puede abrirlo mientras tanto. Con --ledger
// abre el archivo directamente, en modo lectura: sirve solo con el consumidor detenido.
//
// La salida es JSON en stdout. Códigos de salida: 0 si respondió, 1 si no pudo consultar, 2 si el uso no
// es válido
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"time"

	"ticketera/pagos/internal/ledger"
	"ticketera/pagos/internal/salud"
)

const uso = `uso: cobros [--url URL | --ledger RUTA] resumen
       cobros [--url URL | --ledger RUTA] orden (--clave CLAVE | --orden-id ORDEN_ID)
       cobros [--url URL | --ledger RUTA] listar [--limite N]`

// errUso marca un error en los argumentos
var errUso = errors.New("uso inválido")

func main() {
	os.Exit(ejecutar(os.Args[1:], os.Stdout, os.Stderr))
}

func ejecutar(args []string, salida, errores io.Writer) int {
	puerto := os.Getenv("HEALTH_PORT")
	if puerto == "" {
		puerto = "8081"
	}
	global := flag.NewFlagSet("cobros", flag.ContinueOnError)
	global.SetOutput(io.Discard)
	base := global.String("url", "http://127.0.0.1:"+puerto, "URL del consumidor")
	ruta := global.String("ledger", "", "ruta del archivo del registro, con el consumidor detenido")
	if err := global.Parse(args); err != nil || global.NArg() == 0 {
		fmt.Fprintln(errores, uso)
		return 2
	}
	pedido, err := leerPedido(global.Arg(0), global.Args()[1:])
	if err != nil {
		fmt.Fprintf(errores, "%v\n%s\n", err, uso)
		return 2
	}

	ctx, cancelar := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancelar()
	var resultado any
	if *ruta != "" {
		resultado, err = desdeArchivo(ctx, *ruta, pedido)
	} else {
		resultado, err = desdeConsumidor(ctx, *base, pedido)
	}
	if err != nil {
		fmt.Fprintln(errores, "cobros:", err)
		return 1
	}
	if err := json.NewEncoder(salida).Encode(resultado); err != nil {
		return 1
	}
	return 0
}

// pedido es un comando ya validado
type pedido struct {
	comando string
	clave   string
	ordenID string
	limite  int
}

func leerPedido(comando string, args []string) (pedido, error) {
	f := flag.NewFlagSet(comando, flag.ContinueOnError)
	f.SetOutput(io.Discard)
	p := pedido{comando: comando}
	f.StringVar(&p.clave, "clave", "", "idempotencyKey de la orden")
	f.StringVar(&p.ordenID, "orden-id", "", "ordenId de la orden")
	f.IntVar(&p.limite, "limite", 20, "cantidad de cobros")
	if err := f.Parse(args); err != nil || f.NArg() > 0 {
		return p, fmt.Errorf("%w: argumentos de %s", errUso, comando)
	}
	switch comando {
	case "resumen":
	case "orden":
		if (p.clave == "") == (p.ordenID == "") {
			return p, fmt.Errorf("%w: orden necesita --clave o --orden-id, solo uno", errUso)
		}
	case "listar":
		if p.limite < 1 || p.limite > 1000 {
			return p, fmt.Errorf("%w: --limite debe estar entre 1 y 1000", errUso)
		}
	default:
		return p, fmt.Errorf("%w: comando desconocido %q", errUso, comando)
	}
	return p, nil
}

// desdeConsumidor pregunta al consumidor por las rutas /cobros de su puerto de salud
func desdeConsumidor(ctx context.Context, base string, p pedido) (any, error) {
	var ruta string
	switch p.comando {
	case "resumen":
		ruta = "/cobros/resumen"
	case "orden":
		q := url.Values{}
		if p.clave != "" {
			q.Set("clave", p.clave)
		} else {
			q.Set("ordenId", p.ordenID)
		}
		ruta = "/cobros/orden?" + q.Encode()
	case "listar":
		ruta = "/cobros?limite=" + strconv.Itoa(p.limite)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+ruta, nil)
	if err != nil {
		return nil, err
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("el consumidor no respondió en %s: %w", base, err)
	}
	defer resp.Body.Close()
	var cuerpo json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&cuerpo); err != nil {
		return nil, fmt.Errorf("respuesta del consumidor que no es JSON (HTTP %d): %w", resp.StatusCode, err)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("el consumidor respondió %d: %s", resp.StatusCode, cuerpo)
	}
	return cuerpo, nil
}

// desdeArchivo abre el registro en modo lectura
func desdeArchivo(ctx context.Context, ruta string, p pedido) (any, error) {
	l, err := ledger.AbrirLectura(ruta)
	if err != nil {
		return nil, err
	}
	defer l.Close()
	switch p.comando {
	case "resumen":
		return l.Resumir(ctx)
	case "listar":
		return l.Listar(ctx, p.limite)
	}
	return salud.ConsultarOrden(ctx, l, p.clave, p.ordenID)
}
