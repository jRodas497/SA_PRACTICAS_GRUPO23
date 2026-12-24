package ticketera.ordenes.observabilidad;

import io.grpc.StatusRuntimeException;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.context.Scope;
import ticketera.ordenes.aplicacion.CasoCrearOrden;
import ticketera.ordenes.aplicacion.OrdenRegistrada;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.ReservaFallidaException;
import ticketera.ordenes.aplicacion.SolicitudInvalidaException;
import ticketera.ordenes.dominio.SolicitudOrden;
import ticketera.ordenes.fallas.FallasControladas;

/**
 * CrearOrdenInstrumentado envuelve el caso de uso en el span manual ordenes.crear_orden, aplica ahí las fallas
 * controladas y cuenta ticketera_orders_created_total solo cuando la orden quedó publicada. El span CLIENT hacia
 * Inventario y el PRODUCER hacia Kafka quedan como hijos de este span
 */
public class CrearOrdenInstrumentado implements CasoCrearOrden {

    /** SPAN es el nombre del span manual de la compra */
    public static final String SPAN = "ordenes.crear_orden";

    /** OPERACION es el nombre de la operación en los logs de las fallas */
    private static final String OPERACION = "CrearOrden";

    private final CasoCrearOrden caso;
    private final Tracer tracer;
    private final FallasControladas fallas;
    private final ContadorDeOrdenes creadas;

    /** CrearOrdenInstrumentado recibe el caso de uso, el tracer, las fallas y el contador de órdenes */
    public CrearOrdenInstrumentado(CasoCrearOrden caso, Tracer tracer, FallasControladas fallas,
            ContadorDeOrdenes creadas) {
        this.caso = caso;
        this.tracer = tracer;
        this.fallas = fallas;
        this.creadas = creadas;
    }

    /** ejecutar corre el caso de uso dentro del span y deja en él el resultado */
    @Override
    public OrdenRegistrada ejecutar(SolicitudOrden solicitud, String compradorId) {
        Span span = tracer.spanBuilder(SPAN)
                .setAttribute("ticketera.evento_id", texto(solicitud.eventoId()))
                .setAttribute("ticketera.asiento_id", texto(solicitud.asiento()))
                .setAttribute("ticketera.idempotency_key", texto(solicitud.idempotencyKey()))
                .startSpan();
        try (Scope ambito = span.makeCurrent()) {
            fallas.aplicar(OPERACION);
            OrdenRegistrada registrada = caso.ejecutar(solicitud, compradorId);
            span.setAttribute("ticketera.orden_id", registrada.evento().ordenId());
            span.setAttribute("ticketera.reserva_id", registrada.reserva().reservaId());
            span.setAttribute("ticketera.resultado", "creada");
            creadas.sumar();
            return registrada;
        } catch (RuntimeException falla) {
            span.setAttribute("ticketera.resultado", resultado(falla));
            span.setStatus(StatusCode.ERROR, resultado(falla));
            span.recordException(falla);
            throw falla;
        } finally {
            span.end();
        }
    }

    /** resultado resume la causa de la falla con un valor acotado */
    static String resultado(RuntimeException falla) {
        return switch (falla) {
            case SolicitudInvalidaException s -> "INVALID_ARGUMENT";
            case ReservaFallidaException r -> "inventario_" + r.estado().getCode().name();
            case PublicacionFallidaException p -> "kafka_" + p.motivo().name();
            case StatusRuntimeException s -> s.getStatus().getCode().name();
            default -> "error";
        };
    }

    /** texto evita null en los atributos */
    private static String texto(String valor) {
        return valor == null ? "" : valor;
    }
}
