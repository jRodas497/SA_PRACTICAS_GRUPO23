package ticketera.ordenes.grpc;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.grpc.Status;
import io.grpc.stub.StreamObserver;
import ticketera.ordenes.aplicacion.CrearOrden;
import ticketera.ordenes.aplicacion.CrearOrden.OrdenRegistrada;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.SolicitudInvalidaException;
import ticketera.ordenes.dominio.SolicitudOrden;
import ticketera.v1.CrearOrdenRequest;
import ticketera.v1.CrearOrdenResponse;
import ticketera.v1.EstadoOrden;
import ticketera.v1.OrdenesServiceGrpc;

// Adaptador gRPC de OrdenesService: traduce proto <-> caso de uso y cada error a su código de docs/contratos.md
public class OrdenesGrpcService extends OrdenesServiceGrpc.OrdenesServiceImplBase {

    private static final Logger log = LoggerFactory.getLogger(OrdenesGrpcService.class);

    private final CrearOrden crearOrden;

    public OrdenesGrpcService(CrearOrden crearOrden) {
        this.crearOrden = crearOrden;
    }

    @Override
    public void crearOrden(CrearOrdenRequest solicitud, StreamObserver<CrearOrdenResponse> respuesta) {
        try {
            OrdenRegistrada registrada = crearOrden.ejecutar(aSolicitud(solicitud));
            respuesta.onNext(aRespuesta(registrada));
            respuesta.onCompleted();
            // Solo identificadores y ubicación: sin montos ni datos del cliente en los logs
            log.info("Orden publicada ordenId={} topico={} particion={} offset={} versionEsquema={}",
                    registrada.evento().ordenId(), registrada.publicacion().topico(),
                    registrada.publicacion().particion(), registrada.publicacion().offset(),
                    registrada.publicacion().versionEsquema());
        } catch (SolicitudInvalidaException e) {
            respuesta.onError(Status.INVALID_ARGUMENT.withDescription(e.getMessage()).asRuntimeException());
        } catch (PublicacionFallidaException e) {
            log.warn("Publicación fallida motivo={}: {}", e.motivo(), e.getMessage(), e);
            respuesta.onError(estadoDe(e).asRuntimeException());
        } catch (RuntimeException e) {
            log.error("Error inesperado en CrearOrden", e);
            respuesta.onError(Status.INTERNAL.withDescription("Error interno al crear la orden").asRuntimeException());
        }
    }

    // proto3 devuelve "" en campos ausentes; metodo_pago es optional y se puede saber si vino con hasMetodoPago()
    private static SolicitudOrden aSolicitud(CrearOrdenRequest s) {
        return new SolicitudOrden(s.getEventoId(), s.getAsiento(), s.getMonto(), s.getMoneda(),
                s.getIdempotencyKey(), s.hasMetodoPago() ? s.getMetodoPago() : null);
    }

    private static CrearOrdenResponse aRespuesta(OrdenRegistrada r) {
        return CrearOrdenResponse.newBuilder()
                .setOrdenId(r.evento().ordenId())
                .setEstado(EstadoOrden.ESTADO_ORDEN_PENDIENTE_PAGO)
                .setFecha(r.evento().fecha())
                .setTopico(r.publicacion().topico())
                .setParticion(r.publicacion().particion())
                .setOffset(r.publicacion().offset())
                .setVersionEsquema(r.publicacion().versionEsquema())
                .build();
    }

    private static Status estadoDe(PublicacionFallidaException e) {
        return switch (e.motivo()) {
            case SIN_CONFIRMACION -> Status.UNAVAILABLE.withDescription(
                    "Kafka no confirmó la escritura; reintente con la misma idempotency_key");
            case ESQUEMA_NO_REGISTRADO -> Status.FAILED_PRECONDITION.withDescription(
                    "El esquema de OrdenCreada no está registrado en el Registry");
        };
    }
}
