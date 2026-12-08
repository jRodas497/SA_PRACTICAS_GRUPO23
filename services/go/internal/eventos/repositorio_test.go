package eventos

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// rutaDataset es la ubicación del JSON compartido relativa a este paquete
const rutaDataset = "../../../../data/eventos.json"

// sinTexto es el mensaje esperado cuando un campo del segundo evento no es texto
const sinTexto = `evento 2: el campo "%s" falta o no es texto`

// malaFecha es el mensaje esperado cuando la fecha del segundo evento no es válida
const malaFecha = `evento 2: la fecha "%s" no tiene el formato yyyy-MM-ddTHH:mm:ssZ`

// cargarDataset construye el repositorio con el JSON compartido
func cargarDataset(t *testing.T) *Repositorio {
	t.Helper()
	repositorio, err := Cargar(rutaDataset)
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}
	return repositorio
}

// escribirArchivo guarda el contenido en un archivo temporal y devuelve su ruta
func escribirArchivo(t *testing.T, contenido []byte) string {
	t.Helper()
	ruta := filepath.Join(t.TempDir(), "eventos.json")
	if err := os.WriteFile(ruta, contenido, 0o600); err != nil {
		t.Fatalf("no se pudo preparar el archivo: %v", err)
	}
	return ruta
}

// cargarObjetos escribe los objetos como JSON y construye el repositorio
func cargarObjetos(t *testing.T, objetos []map[string]any) (*Repositorio, error) {
	t.Helper()
	contenido, err := json.Marshal(objetos)
	if err != nil {
		t.Fatalf("no se pudo preparar el JSON: %v", err)
	}
	return Cargar(escribirArchivo(t, contenido))
}

// eventosValidos arma la cantidad pedida de eventos correctos con IDs distintos
func eventosValidos(cantidad int) []map[string]any {
	objetos := make([]map[string]any, cantidad)
	for posicion := range objetos {
		objetos[posicion] = map[string]any{
			"id":          fmt.Sprintf("EVT-%04d", posicion+1),
			"nombre":      "Nombre",
			"descripcion": "Descripción",
			"fecha":       "2027-03-26T19:00:00Z",
			"ubicacion":   "Ubicación",
		}
	}
	return objetos
}

// cambio modifica los eventos de un caso de prueba
type cambio func([]map[string]any)

// asignar devuelve un cambio que pone el valor en el campo del evento de esa posición
func asignar(posicion int, campo string, valor any) cambio {
	return func(objetos []map[string]any) { objetos[posicion-1][campo] = valor }
}

// quitar devuelve un cambio que borra el campo del evento de esa posición
func quitar(posicion int, campo string) cambio {
	return func(objetos []map[string]any) { delete(objetos[posicion-1], campo) }
}

// TestCargarArchivoInexistente revisa que falle si el archivo no existe
func TestCargarArchivoInexistente(t *testing.T) {
	_, err := Cargar(filepath.Join(t.TempDir(), "no-existe.json"))
	if !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("se obtuvo %v, se esperaba %v", err, fs.ErrNotExist)
	}
}

// TestCargarErrorDeInterpretacion revisa el contenido que no es UTF-8 ni un arreglo de objetos
func TestCargarErrorDeInterpretacion(t *testing.T) {
	casos := []struct {
		nombre    string
		contenido string
	}{
		{nombre: "JSON roto", contenido: `[{"id": "EVT-0001"`},
		{nombre: "raíz objeto", contenido: `{"id": "EVT-0001"}`},
		{nombre: "raíz null", contenido: `null`},
		{nombre: "elemento número", contenido: `[{}, 1]`},
		{nombre: "elemento arreglo", contenido: `[["EVT-0001", "a", "b", "c", "d"]]`},
		{nombre: "elemento null", contenido: `[{}, null]`},
		{nombre: "UTF-8 inválido", contenido: "[{\"nombre\": \"\xff\"}]"},
	}

	for _, caso := range casos {
		t.Run(caso.nombre, func(t *testing.T) {
			_, err := Cargar(escribirArchivo(t, []byte(caso.contenido)))
			if err == nil || !strings.HasPrefix(err.Error(), "no se pudo interpretar el archivo de eventos") {
				t.Fatalf("se obtuvo %v, se esperaba un error de interpretación", err)
			}
		})
	}
}

// TestCargarCantidad revisa el mínimo de eventos
func TestCargarCantidad(t *testing.T) {
	casos := []struct {
		cantidad int
		mensaje  string
	}{
		{cantidad: 0, mensaje: "se necesitan al menos 50 eventos, hay 0"},
		{cantidad: 49, mensaje: "se necesitan al menos 50 eventos, hay 49"},
		{cantidad: 50},
	}

	for _, caso := range casos {
		t.Run(fmt.Sprint(caso.cantidad), func(t *testing.T) {
			_, err := cargarObjetos(t, eventosValidos(caso.cantidad))
			revisarMensaje(t, err, caso.mensaje)
		})
	}
}

// TestCargarValidacion revisa cada regla sobre los campos y el orden en que se informan
func TestCargarValidacion(t *testing.T) {
	casos := []struct {
		nombre  string
		cambios []cambio
		mensaje string
	}{
		{nombre: "falta id", cambios: []cambio{quitar(2, "id")}, mensaje: fmt.Sprintf(sinTexto, "id")},
		{nombre: "falta nombre", cambios: []cambio{quitar(2, "nombre")}, mensaje: fmt.Sprintf(sinTexto, "nombre")},
		{nombre: "falta descripcion", cambios: []cambio{quitar(2, "descripcion")}, mensaje: fmt.Sprintf(sinTexto, "descripcion")},
		{nombre: "falta fecha", cambios: []cambio{quitar(2, "fecha")}, mensaje: fmt.Sprintf(sinTexto, "fecha")},
		{nombre: "falta ubicacion", cambios: []cambio{quitar(2, "ubicacion")}, mensaje: fmt.Sprintf(sinTexto, "ubicacion")},
		{nombre: "campo null", cambios: []cambio{asignar(2, "nombre", nil)}, mensaje: fmt.Sprintf(sinTexto, "nombre")},
		{nombre: "campo número", cambios: []cambio{asignar(2, "id", 7)}, mensaje: fmt.Sprintf(sinTexto, "id")},
		{nombre: "clave ID", cambios: []cambio{quitar(2, "id"), asignar(2, "ID", "EVT-0002")}, mensaje: fmt.Sprintf(sinTexto, "id")},
		{nombre: "orden de los campos", cambios: []cambio{quitar(2, "fecha"), quitar(2, "nombre")}, mensaje: fmt.Sprintf(sinTexto, "nombre")},
		{nombre: "campos antes que id vacío", cambios: []cambio{asignar(2, "id", ""), quitar(2, "ubicacion")}, mensaje: fmt.Sprintf(sinTexto, "ubicacion")},
		{nombre: "id vacío", cambios: []cambio{asignar(2, "id", "")}, mensaje: "evento 2: el id está vacío"},
		{nombre: "id con espacios", cambios: []cambio{asignar(2, "id", " ")}},
		{nombre: "id repetido", cambios: []cambio{asignar(2, "id", "EVT-0001")}, mensaje: `evento 2: el id "EVT-0001" está repetido`},
		{nombre: "id repetido antes que fecha", cambios: []cambio{asignar(2, "id", "EVT-0001"), asignar(2, "fecha", "")}, mensaje: `evento 2: el id "EVT-0001" está repetido`},
		{nombre: "primer evento con error", cambios: []cambio{quitar(3, "id"), asignar(2, "id", "")}, mensaje: "evento 2: el id está vacío"},
		{nombre: "textos vacíos", cambios: []cambio{asignar(2, "nombre", ""), asignar(2, "descripcion", ""), asignar(2, "ubicacion", "")}},
		{nombre: "campo adicional", cambios: []cambio{asignar(2, "precio", 10)}},
		{nombre: "fecha vacía", cambios: []cambio{asignar(2, "fecha", "")}, mensaje: fmt.Sprintf(malaFecha, "")},
		{nombre: "día inexistente", cambios: []cambio{asignar(2, "fecha", "2027-02-30T19:00:00Z")}, mensaje: fmt.Sprintf(malaFecha, "2027-02-30T19:00:00Z")},
		{nombre: "año bisiesto", cambios: []cambio{asignar(2, "fecha", "2028-02-29T19:00:00Z")}},
		{nombre: "año no bisiesto", cambios: []cambio{asignar(2, "fecha", "2100-02-29T19:00:00Z")}, mensaje: fmt.Sprintf(malaFecha, "2100-02-29T19:00:00Z")},
		{nombre: "hora de un dígito", cambios: []cambio{asignar(2, "fecha", "2027-03-26T9:00:00Z")}, mensaje: fmt.Sprintf(malaFecha, "2027-03-26T9:00:00Z")},
		{nombre: "decimales", cambios: []cambio{asignar(2, "fecha", "2027-03-26T19:00:00.5Z")}, mensaje: fmt.Sprintf(malaFecha, "2027-03-26T19:00:00.5Z")},
		{nombre: "desfase", cambios: []cambio{asignar(2, "fecha", "2027-03-26T19:00:00+00:00")}, mensaje: fmt.Sprintf(malaFecha, "2027-03-26T19:00:00+00:00")},
		{nombre: "segundo 60", cambios: []cambio{asignar(2, "fecha", "2027-03-26T19:00:60Z")}, mensaje: fmt.Sprintf(malaFecha, "2027-03-26T19:00:60Z")},
		{nombre: "hora 24", cambios: []cambio{asignar(2, "fecha", "2027-03-26T24:00:00Z")}, mensaje: fmt.Sprintf(malaFecha, "2027-03-26T24:00:00Z")},
	}

	for _, caso := range casos {
		t.Run(caso.nombre, func(t *testing.T) {
			objetos := eventosValidos(MaximoListado)
			for _, aplicar := range caso.cambios {
				aplicar(objetos)
			}

			_, err := cargarObjetos(t, objetos)
			revisarMensaje(t, err, caso.mensaje)
		})
	}
}

// revisarMensaje exige el mensaje de error indicado, o ningún error si está vacío
func revisarMensaje(t *testing.T, err error, mensaje string) {
	t.Helper()
	obtenido := ""
	if err != nil {
		obtenido = err.Error()
	}
	if obtenido != mensaje {
		t.Fatalf("se obtuvo el error %q, se esperaba %q", obtenido, mensaje)
	}
}

// TestTotal revisa la cantidad de eventos del JSON compartido
func TestTotal(t *testing.T) {
	if total := cargarDataset(t).Total(); total != 1000 {
		t.Fatalf("se obtuvieron %d eventos, se esperaban 1000", total)
	}
}

// TestPrimeros revisa que se devuelvan los primeros 50 eventos en su orden original
func TestPrimeros(t *testing.T) {
	primeros := cargarDataset(t).Primeros()
	if len(primeros) != 50 {
		t.Fatalf("se obtuvieron %d eventos, se esperaban 50", len(primeros))
	}

	for posicion, evento := range primeros {
		if esperado := fmt.Sprintf("EVT-%04d", posicion+1); evento.ID != esperado {
			t.Fatalf("en la posición %d se obtuvo %q, se esperaba %q", posicion, evento.ID, esperado)
		}
	}
}

// TestPrimerosRespetaElArchivo revisa que no se reordenen los eventos
func TestPrimerosRespetaElArchivo(t *testing.T) {
	objetos := eventosValidos(MaximoListado + 1)
	slices.Reverse(objetos)

	repositorio, err := cargarObjetos(t, objetos)
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}

	primeros := repositorio.Primeros()
	if len(primeros) != 50 || primeros[0].ID != "EVT-0051" || primeros[49].ID != "EVT-0002" {
		t.Fatalf("se obtuvo %+v, se esperaban de EVT-0051 a EVT-0002", primeros)
	}
}

// TestObtener revisa la búsqueda exacta por ID
func TestObtener(t *testing.T) {
	repositorio := cargarDataset(t)

	casos := []struct {
		id     string
		existe bool
	}{
		{id: "EVT-0001", existe: true},
		{id: "EVT-1000", existe: true},
		{id: "evt-0001", existe: false},
		{id: " EVT-0001 ", existe: false},
		{id: "", existe: false},
	}

	for _, caso := range casos {
		t.Run(fmt.Sprintf("%q", caso.id), func(t *testing.T) {
			evento, existe := repositorio.Obtener(caso.id)
			if existe != caso.existe {
				t.Fatalf("existe = %t, se esperaba %t", existe, caso.existe)
			}
			if existe && evento.ID != caso.id {
				t.Fatalf("se obtuvo el ID %q, se esperaba %q", evento.ID, caso.id)
			}
		})
	}
}
