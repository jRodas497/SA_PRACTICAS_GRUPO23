// Package codec lee y escribe los eventos en el formato del cable acordado (docs/contrato-integracion.md, sección 3):
// byte mágico 0, id del esquema escritor en 4 bytes big-endian y el cuerpo en Avro binario.
//
// Para leer OrdenCreada pide al Registry el esquema escritor por su id y lo resuelve contra el lector v1
// (schemas/OrdenCreada-v1.avsc) con las reglas de resolución de Avro: un campo que el lector no conoce,
// como metodoPago de v2, se descarta, y un escritor incompatible se rechaza. Para escribir PagoProcesado
// y OrdenDLQ busca en el Registry el id de esos esquemas, sin registrarlos
package codec

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	"github.com/hamba/avro/v2"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/registro"
)

// Archivos de schemas/ que usa el consumidor. Solo el lector v1 de OrdenCreada: es el que tiene que seguir
// funcionando cuando el productor pase a v2
const (
	ArchivoLectorOrden = "OrdenCreada-v1.avsc"
	ArchivoPago        = "PagoProcesado.avsc"
	ArchivoDLQ         = "OrdenDLQ.avsc"
)

const (
	byteMagico    = 0x00
	largoCabecera = 5
)

// ErrorDeserializacion marca un mensaje que no se puede leer y que no se podrá leer reintentando: sin la
// cabecera del Registry, con un id que el Registry no tiene, con un escritor incompatible con el lector v1 o
// con un cuerpo Avro roto. El consumidor lo envía a la DLQ en vez de reintentarlo
type ErrorDeserializacion struct{ causa error }

func (e *ErrorDeserializacion) Error() string { return e.causa.Error() }
func (e *ErrorDeserializacion) Unwrap() error { return e.causa }

// EsDeserializacion dice si err es un ErrorDeserializacion. Cualquier otro error al leer (por ejemplo, el
// Registry caído) es transitorio
func EsDeserializacion(err error) bool {
	var d *ErrorDeserializacion
	return errors.As(err, &d)
}

func deserializacion(formato string, args ...any) error {
	return &ErrorDeserializacion{causa: fmt.Errorf(formato, args...)}
}

// Enmarcar antepone la cabecera de 5 bytes al cuerpo Avro
func Enmarcar(id int, cuerpo []byte) []byte {
	b := make([]byte, largoCabecera, largoCabecera+len(cuerpo))
	b[0] = byteMagico
	binary.BigEndian.PutUint32(b[1:largoCabecera], uint32(id))
	return append(b, cuerpo...)
}

// Desenmarcar separa el id del esquema escritor y el cuerpo Avro
func Desenmarcar(valor []byte) (int, []byte, error) {
	if len(valor) == 0 {
		return 0, nil, deserializacion("mensaje vacío: falta la cabecera del Registry (magic byte e id de esquema)")
	}
	if valor[0] != byteMagico {
		detalle := fmt.Sprintf("primer byte 0x%02x en lugar del magic byte 0x00", valor[0])
		if valor[0] == '{' {
			detalle += ": JSON sin esquema"
		}
		return 0, nil, deserializacion("%s", detalle)
	}
	if len(valor) < largoCabecera {
		return 0, nil, deserializacion("mensaje de %d bytes: la cabecera del Registry tiene %d", len(valor), largoCabecera)
	}
	return int(binary.BigEndian.Uint32(valor[1:largoCabecera])), valor[largoCabecera:], nil
}

// Esquemas son los .avsc de la carpeta schemas/ que el consumidor necesita, ya analizados
type Esquemas struct {
	LectorOrden avro.Schema
	Pago        avro.Schema
	DLQ         avro.Schema
	textoPago   string
	textoDLQ    string
}

// CargarEsquemas lee los .avsc de dir. En la imagen, dir es /app/schemas, copiado de schemas/ al construir:
// la carpeta schemas/ sigue siendo la única fuente
func CargarEsquemas(dir string) (*Esquemas, error) {
	leer := func(nombre string) (avro.Schema, string, error) {
		b, err := os.ReadFile(filepath.Join(dir, nombre))
		if err != nil {
			return nil, "", fmt.Errorf("leer el esquema %s: %w", nombre, err)
		}
		s, err := Parsear(string(b))
		if err != nil {
			return nil, "", fmt.Errorf("analizar el esquema %s: %w", nombre, err)
		}
		return s, string(b), nil
	}
	var e Esquemas
	var err error
	if e.LectorOrden, _, err = leer(ArchivoLectorOrden); err != nil {
		return nil, err
	}
	if e.Pago, e.textoPago, err = leer(ArchivoPago); err != nil {
		return nil, err
	}
	if e.DLQ, e.textoDLQ, err = leer(ArchivoDLQ); err != nil {
		return nil, err
	}
	return &e, nil
}

// Parsear analiza un esquema con una caché propia. La caché global de la biblioteca se indexa por nombre
// completo, y v1, v2 y el esquema incompatible comparten ticketera.eventos.OrdenCreada
func Parsear(texto string) (avro.Schema, error) {
	return avro.ParseWithCache(texto, "", &avro.SchemaCache{})
}

// Registro es lo que el codec necesita del Registry; lo implementa *registro.Cliente
type Registro interface {
	EsquemaPorID(ctx context.Context, id int) (string, error)
	IDDeEsquema(ctx context.Context, subject, esquema string) (int, error)
}

// Codec decodifica OrdenCreada y codifica PagoProcesado y OrdenDLQ. Guarda en memoria los esquemas
// resueltos por id y los ids de salida: el id de un esquema no cambia en un Registry
type Codec struct {
	reg         Registro
	esq         *Esquemas
	subjectPago string
	subjectDLQ  string
	compat      *avro.SchemaCompatibility

	mu       sync.Mutex
	lectores map[int]avro.Schema
	salidas  map[string]int
}

// Nuevo crea el codec. Los subjects siguen la estrategia por tópico: <tópico>-value
func Nuevo(reg Registro, esq *Esquemas, subjectPago, subjectDLQ string) *Codec {
	return &Codec{
		reg:         reg,
		esq:         esq,
		subjectPago: subjectPago,
		subjectDLQ:  subjectDLQ,
		compat:      avro.NewSchemaCompatibility(),
		lectores:    map[int]avro.Schema{},
		salidas:     map[string]int{},
	}
}

// Preparar busca los ids de PagoProcesado y OrdenDLQ en el Registry. Se llama al arrancar para fallar
// pronto si la instalación no los registró
func (c *Codec) Preparar(ctx context.Context) error {
	if _, err := c.idSalida(ctx, c.subjectPago, c.esq.textoPago); err != nil {
		return err
	}
	_, err := c.idSalida(ctx, c.subjectDLQ, c.esq.textoDLQ)
	return err
}

// DecodificarOrden lee un valor de ordenes.creadas con el lector v1. Devuelve ErrorDeserializacion si el
// mensaje no se podrá leer nunca, u otro error si el problema es pasajero (Registry inalcanzable)
func (c *Codec) DecodificarOrden(ctx context.Context, valor []byte) (eventos.OrdenCreada, error) {
	var o eventos.OrdenCreada
	id, cuerpo, err := Desenmarcar(valor)
	if err != nil {
		return o, err
	}
	esquema, err := c.lectorPara(ctx, id)
	if err != nil {
		return o, err
	}
	if err := avro.Unmarshal(esquema, cuerpo, &o); err != nil {
		return eventos.OrdenCreada{}, deserializacion("cuerpo Avro inválido para el esquema id %d: %v", id, err)
	}
	return o, nil
}

// lectorPara devuelve el esquema que lee lo escrito con el id: el escritor resuelto contra el lector v1
func (c *Codec) lectorPara(ctx context.Context, id int) (avro.Schema, error) {
	c.mu.Lock()
	s, ok := c.lectores[id]
	c.mu.Unlock()
	if ok {
		return s, nil
	}
	texto, err := c.reg.EsquemaPorID(ctx, id)
	if errors.Is(err, registro.ErrNoEncontrado) {
		return nil, deserializacion("el esquema id %d no existe en el Registry: %v", id, err)
	}
	if err != nil {
		return nil, fmt.Errorf("pedir el esquema id %d al Registry: %w", id, err)
	}
	escritor, err := Parsear(texto)
	if err != nil {
		return nil, deserializacion("el esquema id %d no es un esquema Avro válido: %v", id, err)
	}
	resuelto, err := c.compat.Resolve(c.esq.LectorOrden, escritor)
	if err != nil {
		return nil, deserializacion("lo escrito con el esquema id %d no se puede leer con OrdenCreada v1: %v", id, err)
	}
	c.mu.Lock()
	c.lectores[id] = resuelto
	c.mu.Unlock()
	return resuelto, nil
}

// CodificarPago escribe un PagoProcesado con la cabecera del Registry
func (c *Codec) CodificarPago(ctx context.Context, p eventos.PagoProcesado) ([]byte, error) {
	return c.codificar(ctx, c.subjectPago, c.esq.textoPago, c.esq.Pago, p)
}

// CodificarDLQ escribe un OrdenDLQ con la cabecera del Registry
func (c *Codec) CodificarDLQ(ctx context.Context, d eventos.OrdenDLQ) ([]byte, error) {
	return c.codificar(ctx, c.subjectDLQ, c.esq.textoDLQ, c.esq.DLQ, d)
}

func (c *Codec) codificar(ctx context.Context, subject, texto string, esquema avro.Schema, v any) ([]byte, error) {
	id, err := c.idSalida(ctx, subject, texto)
	if err != nil {
		return nil, err
	}
	cuerpo, err := avro.Marshal(esquema, v)
	if err != nil {
		return nil, fmt.Errorf("codificar en Avro para %s: %w", subject, err)
	}
	return Enmarcar(id, cuerpo), nil
}

func (c *Codec) idSalida(ctx context.Context, subject, texto string) (int, error) {
	c.mu.Lock()
	id, ok := c.salidas[subject]
	c.mu.Unlock()
	if ok {
		return id, nil
	}
	id, err := c.reg.IDDeEsquema(ctx, subject, texto)
	if errors.Is(err, registro.ErrNoEncontrado) {
		return 0, fmt.Errorf("el esquema de %s no está registrado; lo registra la instalación: %w", subject, err)
	}
	if err != nil {
		return 0, fmt.Errorf("buscar el id del esquema de %s: %w", subject, err)
	}
	c.mu.Lock()
	c.salidas[subject] = id
	c.mu.Unlock()
	return id, nil
}
