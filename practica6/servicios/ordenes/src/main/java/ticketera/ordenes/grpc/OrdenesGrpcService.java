package ticketera.ordenes.grpc;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.stub.StreamObserver;
import ticketera.ordenes.aplicacion.CasoCrearOrden;
import ticketera.ordenes.aplicacion.OrdenRegistrada;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.ReservaFallidaException;
import ticketera.ordenes.aplicacion.SolicitudInvalidaException;
import ticketera.ordenes.dominio.SolicitudOrden;
import ticketera.v1.CrearOrdenRequest;
import ticketera.v1.CrearOrdenResponse;
import ticketera.v1.EstadoOrden;
import ticketera.v1.OrdenesServiceGrpc;

/**
 * OrdenesGrpcService traduce CrearOrden entre gRPC y el caso de uso. Un error de Inventario se devuelve con su mismo
 * estado y trailers; un fallo de Kafka, como UNAVAILABLE para que el cliente reintente con la misma clave
 */
public class OrdenesGrpcService extends OrdenesServiceGrpc.OrdenesServiceImplBase {

    /** LOG registra cada orden y cada rechazo; corre dentro del span de servidor, así lleva el trace_id */
    private static final Logger LOG = LoggerFactory.getLogger(OrdenesGrpcService.class);

    private final CasoCrearOrden crearOrden;
    private final String compradorPorDefecto;

    /** OrdenesGrpcService recibe el caso de uso y el comprador que se usa si la llamada no trae x-comprador-id */
    public OrdenesGrpcService(CasoCrearOrden crearOrden, String compradorPorDefecto) {
        this.crearOrden = crearOrden;
        this.compradorPorDefecto = compradorPorDefecto;
    }

    /** crearOrden responde la orden registrada o el error que corresponde a la causa */
    @Override
    public void crearOrden(CrearOrdenRequest solicitud, StreamObserver<CrearOrdenResponse> respuesta) {
        try {
            OrdenRegistrada registrada = crearOrden.ejecutar(aSolicitud(solicitud),
                    InterceptorDeComprador.actual(compradorPorDefecto));
            LOG.atInfo().addKeyValue("operacion", "CrearOrden")
                    .addKeyValue("ordenId", registrada.evento().ordenId())
                    .addKeyValue("reservaId", registrada.reserva().reservaId())
                    .addKeyValue("topico", registrada.publicacion().topico())
                    .addKeyValue("particion", registrada.publicacion().particion())
                    .addKeyValue("offset", registrada.publicacion().offset())
                    .log("Orden publicada");
            respuesta.onNext(aRespuesta(registrada));
            respuesta.onCompleted();
        } catch (SolicitudInvalidaException e) {
            LOG.atInfo().addKeyValue("operacion", "CrearOrden").addKeyValue("resultado", "INVALID_ARGUMENT")
                    .log("Solicitud inválida: {}", e.getMessage());
            respuesta.onError(Status.INVALID_ARGUMENT.withDescription(e.getMessage()).asRuntimeException());
        } catch (ReservaFallidaException e) {
            LOG.atWarn().addKeyValue("operacion", "ReservarAsiento")
                    .addKeyValue("resultado", e.estado().getCode().name())
                    .log("Inventario no reservó el asiento; la orden no se publica");
            respuesta.onError(e.estado().asRuntimeException(e.finales()));
        } catch (PublicacionFallidaException e) {
            LOG.atWarn().addKeyValue("operacion", "publicar").addKeyValue("resultado", e.motivo().name())
                    .setCause(e).log("Kafka no confirmó la orden; el asiento queda reservado para el reintento");
            respuesta.onError(estadoDe(e).asRuntimeException());
        } catch (StatusRuntimeException e) {
            respuesta.onError(e);
        } catch (RuntimeException e) {
            LOG.atError().addKeyValue("operacion", "CrearOrden").setCause(e).log("Error inesperado en CrearOrden");
            respuesta.onError(Status.INTERNAL.withDescription("Error interno al crear la orden").asRuntimeException());
        }
    }

    /** aSolicitud copia los campos; metodo_pago es null si no vino */
    private static SolicitudOrden aSolicitud(CrearOrdenRequest s) {
        return new SolicitudOrden(s.getEventoId(), s.getAsiento(), s.getMonto(), s.getMoneda(),
                s.getIdempotencyKey(), s.hasMetodoPago() ? s.getMetodoPago() : null);
    }

    /** aRespuesta arma la respuesta con la reserva y la ubicación del evento */
    private static CrearOrdenResponse aRespuesta(OrdenRegistrada r) {
        return CrearOrdenResponse.newBuilder()
                .setOrdenId(r.evento().ordenId())
                .setEstado(EstadoOrden.ESTADO_ORDEN_PENDIENTE_PAGO)
                .setFecha(r.evento().fecha())
                .setTopico(r.publicacion().topico())
                .setParticion(r.publicacion().particion())
                .setOffset(r.publicacion().offset())
                .setVersionEsquema(r.publicacion().versionEsquema())
                .setReservaId(r.reserva().reservaId())
                .build();
    }

    /** estadoDe elige UNAVAILABLE o FAILED_PRECONDITION según el motivo */
    private static Status estadoDe(PublicacionFallidaException e) {
        return switch (e.motivo()) {
            case SIN_CONFIRMACION -> Status.UNAVAILABLE.withDescription(
                    "Kafka no confirmó la escritura; reintente con la misma idempotency_key");
            case ESQUEMA_NO_REGISTRADO -> Status.FAILED_PRECONDITION.withDescription(
                    "El esquema de OrdenCreada no está registrado en el Registry");
        };
    }
}
