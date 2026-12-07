package eventos

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"testing"
)

// rutaDataset es la ubicación del JSON compartido relativa a este paquete
const rutaDataset = "../../../../data/eventos.json"

// cargarDataset construye el repositorio con el JSON compartido
func cargarDataset(t *testing.T) *Repositorio {
	t.Helper()
	repositorio, err := Cargar(rutaDataset)
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}
	return repositorio
}

// TestCargarArchivoInexistente revisa que falle si el archivo no existe
func TestCargarArchivoInexistente(t *testing.T) {
	_, err := Cargar(filepath.Join(t.TempDir(), "no-existe.json"))
	if !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("se obtuvo %v, se esperaba %v", err, fs.ErrNotExist)
	}
}

// TestCargarJSONRoto revisa que falle si el contenido no se puede interpretar
func TestCargarJSONRoto(t *testing.T) {
	ruta := filepath.Join(t.TempDir(), "roto.json")
	if err := os.WriteFile(ruta, []byte(`[{"id": "EVT-0001"`), 0o600); err != nil {
		t.Fatalf("no se pudo preparar el archivo: %v", err)
	}

	if _, err := Cargar(ruta); err == nil {
		t.Fatal("se esperaba un error con el JSON roto")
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

// TestPrimerosConPocosEventos revisa que no se exceda la cantidad disponible
func TestPrimerosConPocosEventos(t *testing.T) {
	ruta := filepath.Join(t.TempDir(), "pocos.json")
	if err := os.WriteFile(ruta, []byte(`[{"id": "B"}, {"id": "A"}]`), 0o600); err != nil {
		t.Fatalf("no se pudo preparar el archivo: %v", err)
	}

	repositorio, err := Cargar(ruta)
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}

	primeros := repositorio.Primeros()
	if len(primeros) != 2 || primeros[0].ID != "B" || primeros[1].ID != "A" {
		t.Fatalf("se obtuvo %+v, se esperaban B y A", primeros)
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
