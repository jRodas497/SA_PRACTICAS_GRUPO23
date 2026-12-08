// eventos mantiene en memoria el catálogo de eventos y permite consultarlo
package eventos

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"time"
	"unicode/utf8"
)

// MaximoListado es la cantidad máxima de eventos que devuelve Primeros
const MaximoListado = 50

// formatoFecha es el formato exacto que debe tener la fecha de cada evento
const formatoFecha = "2006-01-02T15:04:05Z"

// Evento representa un evento tal como aparece en el archivo JSON
type Evento struct {
	ID          string
	Nombre      string
	Descripcion string
	Fecha       string
	Ubicacion   string
}

// Repositorio guarda los eventos en su orden original junto con un índice por ID
type Repositorio struct {
	eventos []Evento
	indice  map[string]int
}

// Cargar lee el archivo JSON de la ruta recibida, lo valida y construye el repositorio
func Cargar(ruta string) (*Repositorio, error) {
	contenido, err := os.ReadFile(ruta)
	if err != nil {
		return nil, fmt.Errorf("no se pudo leer el archivo de eventos: %w", err)
	}

	objetos, err := interpretar(contenido)
	if err != nil {
		return nil, fmt.Errorf("no se pudo interpretar el archivo de eventos %q: %w", ruta, err)
	}

	return construir(objetos)
}

// interpretar decodifica el contenido y exige UTF-8 válido y un arreglo cuyos elementos sean objetos
func interpretar(contenido []byte) ([]map[string]any, error) {
	if !utf8.Valid(contenido) {
		return nil, errors.New("el contenido no es UTF-8 válido")
	}

	var objetos []map[string]any
	if err := json.Unmarshal(contenido, &objetos); err != nil {
		return nil, err
	}

	if objetos == nil {
		return nil, errors.New("la raíz no es un arreglo")
	}
	for posicion, objeto := range objetos {
		if objeto == nil {
			return nil, fmt.Errorf("el elemento %d no es un objeto", posicion+1)
		}
	}

	return objetos, nil
}

// construir valida los objetos en su orden y arma el repositorio, o devuelve el primer error
func construir(objetos []map[string]any) (*Repositorio, error) {
	if len(objetos) < MaximoListado {
		return nil, fmt.Errorf("se necesitan al menos %d eventos, hay %d", MaximoListado, len(objetos))
	}

	lista := make([]Evento, len(objetos))
	indice := make(map[string]int, len(objetos))
	for posicion, objeto := range objetos {
		evento, err := leerEvento(objeto)
		if err != nil {
			return nil, fmt.Errorf("evento %d: %w", posicion+1, err)
		}
		if _, repetido := indice[evento.ID]; repetido {
			return nil, fmt.Errorf("evento %d: el id \"%s\" está repetido", posicion+1, evento.ID)
		}
		if !fechaValida(evento.Fecha) {
			return nil, fmt.Errorf("evento %d: la fecha \"%s\" no tiene el formato yyyy-MM-ddTHH:mm:ssZ", posicion+1, evento.Fecha)
		}
		lista[posicion] = evento
		indice[evento.ID] = posicion
	}

	return &Repositorio{eventos: lista, indice: indice}, nil
}

// leerEvento arma un evento si todos sus campos son texto y el id no está vacío
func leerEvento(objeto map[string]any) (Evento, error) {
	var evento Evento
	campos := []struct {
		nombre  string
		destino *string
	}{
		{"id", &evento.ID},
		{"nombre", &evento.Nombre},
		{"descripcion", &evento.Descripcion},
		{"fecha", &evento.Fecha},
		{"ubicacion", &evento.Ubicacion},
	}

	for _, campo := range campos {
		texto, esTexto := objeto[campo.nombre].(string)
		if !esTexto {
			return Evento{}, fmt.Errorf("el campo \"%s\" falta o no es texto", campo.nombre)
		}
		*campo.destino = texto
	}

	if evento.ID == "" {
		return Evento{}, errors.New("el id está vacío")
	}

	return evento, nil
}

// fechaValida indica si el texto es una fecha y hora existente escrita con el formato exacto
func fechaValida(texto string) bool {
	fecha, err := time.Parse(formatoFecha, texto)
	return err == nil && fecha.Format(formatoFecha) == texto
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
