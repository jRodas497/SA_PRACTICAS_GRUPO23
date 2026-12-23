// Package eventos define los eventos del contrato Avro (carpeta schemas/) tal como los usa el consumidor de
// pagos, y las reglas que aplica a una orden antes de cobrarla. No conoce Kafka, Redis ni el Registry
package eventos

import (
	"crypto/md5"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Estados de PagoProcesado (schemas/PagoProcesado.avsc)
const (
	PagoAprobado  = "APROBADO"
	PagoRechazado = "RECHAZADO"
)

// Tipos de error de OrdenDLQ (schemas/OrdenDLQ.avsc)
const (
	ErrorCobroFallido    = "COBRO_FALLIDO"
	ErrorDeserializacion = "DESERIALIZACION"
	ErrorValidacion      = "VALIDACION"
	ErrorConflicto       = "CONFLICTO_IDEMPOTENCIA"
)

// OrdenCreada es lo que el consumidor lee de ordenes.creadas con el esquema lector v1
// (schemas/OrdenCreada-v1.avsc). Un evento escrito con v2 llega aquí sin metodoPago: Avro lo descarta al
// resolver el esquema escritor contra este lector
type OrdenCreada struct {
	OrdenID        string `avro:"ordenId"`
	EventoID       string `avro:"eventoId"`
	Asiento        string `avro:"asiento"`
	Monto          int64  `avro:"monto"`
	Moneda         string `avro:"moneda"`
	IdempotencyKey string `avro:"idempotencyKey"`
	Fecha          string `avro:"fecha"`
}

// PagoProcesado es el resultado del cobro que se publica en pagos.procesados (schemas/PagoProcesado.avsc)
type PagoProcesado struct {
	OrdenID        string  `avro:"ordenId"`
	IdempotencyKey string  `avro:"idempotencyKey"`
	PagoID         string  `avro:"pagoId"`
	Estado         string  `avro:"estado"`
	Monto          int64   `avro:"monto"`
	Moneda         string  `avro:"moneda"`
	Fecha          string  `avro:"fecha"`
	Motivo         *string `avro:"motivo"`
}

// OrdenDLQ es el mensaje que se publica en ordenes.dlq (schemas/OrdenDLQ.avsc). Los campos nulos de Avro
// son punteros; payloadOriginal es nulo cuando el slice es nil
type OrdenDLQ struct {
	OrdenID         *string `avro:"ordenId"`
	IdempotencyKey  *string `avro:"idempotencyKey"`
	TopicoOrigen    string  `avro:"topicoOrigen"`
	ParticionOrigen int32   `avro:"particionOrigen"`
	OffsetOrigen    int64   `avro:"offsetOrigen"`
	GrupoConsumidor string  `avro:"grupoConsumidor"`
	TipoError       string  `avro:"tipoError"`
	Error           string  `avro:"error"`
	Intentos        int32   `avro:"intentos"`
	Fecha           string  `avro:"fecha"`
	PayloadOriginal []byte  `avro:"payloadOriginal"`
}

// ErrOrdenInvalida marca una orden que nunca se podrá cobrar tal como viene; va a la DLQ como VALIDACION
var ErrOrdenInvalida = errors.New("orden inválida")

var (
	reClave  = regexp.MustCompile(`^[A-Za-z0-9_-]{8,128}$`)
	reMoneda = regexp.MustCompile(`^[A-Z]{3}$`)
)

// Validar revisa lo que el cobro necesita: clave con el formato de docs/contrato-integracion.md, ordenId derivado de
// esa clave, monto positivo, moneda de 3 letras e ids no vacíos. Lista todos los campos inválidos
func (o OrdenCreada) Validar() error {
	var fallas []string
	if !reClave.MatchString(o.IdempotencyKey) {
		fallas = append(fallas, "idempotencyKey: debe tener de 8 a 128 caracteres A-Z, a-z, 0-9, guion o guion bajo")
	} else if o.OrdenID != OrdenIDPara(o.IdempotencyKey) {
		fallas = append(fallas, `ordenId: no es el UUID v3 de "orden:" + idempotencyKey (docs/contrato-integracion.md)`)
	}
	if strings.TrimSpace(o.EventoID) == "" {
		fallas = append(fallas, "eventoId: vacío")
	}
	if strings.TrimSpace(o.Asiento) == "" {
		fallas = append(fallas, "asiento: vacío")
	}
	if o.Monto <= 0 {
		fallas = append(fallas, "monto: debe ser mayor que 0")
	}
	if !reMoneda.MatchString(o.Moneda) {
		fallas = append(fallas, "moneda: debe tener 3 letras mayúsculas")
	}
	if strings.TrimSpace(o.Fecha) == "" {
		fallas = append(fallas, "fecha: vacía")
	}
	if len(fallas) > 0 {
		return fmt.Errorf("%w: %s", ErrOrdenInvalida, strings.Join(fallas, "; "))
	}
	return nil
}

// Huella resume los datos de la orden que no pueden cambiar entre dos mensajes con la misma clave: ordenId,
// eventoId, asiento, monto y moneda. No usa fecha (cambia en cada CrearOrden) ni metodoPago (el lector v1
// no lo ve). Dos mensajes con la misma clave y distinta huella son un conflicto de idempotencia
func (o OrdenCreada) Huella() string {
	h := sha256.New()
	for _, campo := range []string{o.OrdenID, o.EventoID, o.Asiento, strconv.FormatInt(o.Monto, 10), o.Moneda} {
		h.Write([]byte(campo))
		h.Write([]byte{0x1f}) // separador de unidad: "AB"+"C" y "A"+"BC" dan huellas distintas
	}
	return hex.EncodeToString(h.Sum(nil))
}

// OrdenIDPara deriva el ordenId de la clave igual que el productor: UUID.nameUUIDFromBytes de Java, que es
// el MD5 de "orden:" + clave con la versión 3 y la variante IETF. Ejemplo: idem-fixture-0001 →
// 32b724c4-6d8c-34c2-9956-92d58b8418ff
func OrdenIDPara(clave string) string {
	h := md5.Sum([]byte("orden:" + clave))
	h[6] = h[6]&0x0f | 0x30
	h[8] = h[8]&0x3f | 0x80
	return formatoUUID(h)
}

// NuevoPagoID genera el id de un cobro: "pago-" + UUID v4. Se genera una sola vez, dentro de la transacción
// que registra el cobro; los reenvíos del resultado usan el guardado
func NuevoPagoID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		// crypto/rand no devuelve errores desde Go 1.24; si el sistema no tiene entropía el programa termina
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return "pago-" + formatoUUID(b)
}

func formatoUUID(b [16]byte) string {
	s := hex.EncodeToString(b[:])
	return s[0:8] + "-" + s[8:12] + "-" + s[12:16] + "-" + s[16:20] + "-" + s[20:32]
}

// FechaISO escribe una fecha como en todo el contrato: ISO 8601 en UTC con milisegundos
// (2026-12-13T18:00:00.000Z)
func FechaISO(t time.Time) string {
	return t.UTC().Format("2006-01-02T15:04:05.000Z")
}
