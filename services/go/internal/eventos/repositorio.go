// eventos mantiene en memoria el catálogo de eventos y permite consultarlo
package eventos

import (
	"encoding/json"
	"fmt"
	"os"
)

// MaximoListado es la cantidad máxima de eventos que devuelve Primeros
const MaximoListado = 50

// Evento representa un evento tal como aparece en el archivo JSON
type Evento struct {
	ID          string `json:"id"`
	Nombre      string `json:"nombre"`
	Descripcion string `json:"descripcion"`
	Fecha       string `json:"fecha"`
	Ubicacion   string `json:"ubicacion"`
}

// Repositorio guarda los eventos en su orden original junto con un índice por ID
type Repositorio struct {
	eventos []Evento
	indice  map[string]int
}

// Cargar lee el archivo JSON de la ruta recibida y construye el repositorio
func Cargar(ruta string) (*Repositorio, error) {
	contenido, err := os.ReadFile(ruta)
	if err != nil {
		return nil, fmt.Errorf("no se pudo leer el archivo de eventos: %w", err)
	}

	var lista []Evento
	if err := json.Unmarshal(contenido, &lista); err != nil {
		return nil, fmt.Errorf("no se pudo interpretar el archivo de eventos %q: %w", ruta, err)
	}

	indice := make(map[string]int, len(lista))
	for posicion, evento := range lista {
		indice[evento.ID] = posicion
	}

	return &Repositorio{eventos: lista, indice: indice}, nil
}

// Obtener busca un evento por su ID exacto e indica si existe
func (r *Repositorio) Obtener(id string) (Evento, bool) {
	posicion, existe := r.indice[id]
	if !existe {
		return Evento{}, false
	}
	return r.eventos[posicion], true
}

// Primeros devuelve, para solo lectura, los primeros eventos hasta el máximo del listado
func (r *Repositorio) Primeros() []Evento {
	cantidad := min(len(r.eventos), MaximoListado)
	return r.eventos[:cantidad:cantidad]
}

// Total devuelve la cantidad de eventos cargados
func (r *Repositorio) Total() int {
	return len(r.eventos)
}
