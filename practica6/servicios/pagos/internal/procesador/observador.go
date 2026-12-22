package procesador

import (
	"errors"
	"time"

	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/trace"

	"ticketera/pagos/internal/eventos"
	"ticketera/pagos/internal/ledger"
)

// Códigos con los que termina un intento, con los nombres de gRPC que usan los tres servicios. Es la lista
// completa de valores de la etiqueta code. Todo lo que no es OK cuenta como error
const (
	CodigoOK          = "OK"               // cobrada (aprobada o rechazada) o repetida
	CodigoInvalido    = "INVALID_ARGUMENT" // mensaje ilegible o inválido: DLQ
	CodigoConflicto   = "ALREADY_EXISTS"   // la clave ya pertenece a otra orden: DLQ
	CodigoCobro       = "UNAVAILABLE"      // la pasarela falló todos los intentos: DLQ
	CodigoLease       = "ABORTED"          // otro proceso tiene la orden: se reintenta
	CodigoDependencia = "INTERNAL"         // falló Kafka, Redis, el Registry o el registro de cobros: se reintenta
)

// Codigos lista los valores posibles, para crear todas las series en cero
var Codigos = []string{CodigoOK, CodigoInvalido, CodigoConflicto, CodigoCobro, CodigoLease, CodigoDependencia}

// Observador recibe lo que se mide; lo implementa observabilidad.Metricas
type Observador interface {
	Peticion(codigo string, duracion time.Duration)
	Pago(estado string)
}

type sinObservador struct{}

func (sinObservador) Peticion(string, time.Duration) {}
func (sinObservador) Pago(string)                    {}

// codigoDe traduce el final de un intento a su código. Un rechazo de la pasarela es un resultado de negocio,
// no un error: lo cuenta ticketera_payments_rejected_total
func codigoDe(err error, tipoDLQ string) string {
	switch {
	case errors.Is(err, ErrLeaseOcupado):
		return CodigoLease
	case err != nil:
		return CodigoDependencia
	}
	switch tipoDLQ {
	case "":
		return CodigoOK
	case eventos.ErrorCobroFallido:
		return CodigoCobro
	case eventos.ErrorConflicto:
		return CodigoConflicto
	default:
		return CodigoInvalido
	}
}

// cerrarCobro anota en el span el resultado del cobro y lo termina
func cerrarCobro(span trace.Span, r ledger.Intento, err error) {
	switch {
	case err != nil:
		span.RecordError(err)
		span.SetStatus(codes.Error, err.Error())
	case r.Agotado:
		span.SetStatus(codes.Error, "el cobro falló todos los intentos: "+r.UltimoError)
	case r.Cobro != nil:
		span.SetAttributes(attribute.String("ticketera.pago.id", r.Cobro.PagoID),
			attribute.String("ticketera.pago.estado", r.Cobro.Estado))
	}
	span.End()
}
