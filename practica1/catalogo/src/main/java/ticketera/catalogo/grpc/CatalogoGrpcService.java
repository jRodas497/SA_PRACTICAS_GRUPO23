package ticketera.catalogo.grpc;

import java.time.Instant;
import java.util.function.Supplier;

import com.google.protobuf.Timestamp;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.stub.StreamObserver;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.TransientDataAccessException;
import org.springframework.stereotype.Service;

import ticketera.catalogo.application.CatalogoService;
import ticketera.catalogo.application.EventoNoEncontradoException;
import ticketera.catalogo.v1.*;

/** Adaptador del contrato Protobuf a la persistencia del dominio. */
@Service
@ConditionalOnProperty(name = "catalogo.grpc.enabled", havingValue = "true")
public class CatalogoGrpcService extends ServicioCatalogoGrpc.ServicioCatalogoImplBase {
    private static final Logger LOG = LoggerFactory.getLogger(CatalogoGrpcService.class);
    private final CatalogoService catalogo;

    public CatalogoGrpcService(CatalogoService catalogo) {
        this.catalogo = catalogo;
    }

    @Override
    public void listarEventos(ListarEventosRequest request, StreamObserver<ListarEventosResponse> observer) {
        responder("ListarEventos", observer, () -> ListarEventosResponse.newBuilder()
                .addAllEventos(catalogo.listar().stream().map(CatalogoGrpcService::aProto).toList()).build());
    }

    @Override
    public void obtenerEvento(ObtenerEventoRequest request, StreamObserver<Evento> observer) {
        responder("ObtenerEvento", observer, () -> aProto(catalogo.obtener(request.getId())));
    }

    @Override
    public void crearEvento(CrearEventoRequest request, StreamObserver<Evento> observer) {
        responder("CrearEvento", observer, () -> {
            if (!request.hasFecha()) {
                throw invalido("Fecha obligatoria");
            }
            var fecha = request.getFecha();
            // Rango oficial de Timestamp: años 0001 a 9999, nanos no negativos.
            if (fecha.getSeconds() < -62135596800L || fecha.getSeconds() > 253402300799L
                    || fecha.getNanos() < 0 || fecha.getNanos() > 999999999) {
                throw invalido("Fecha fuera del rango Protobuf");
            }
            return aProto(catalogo.crear(request.getNombre(), request.getDescripcion(),
                    Instant.ofEpochSecond(fecha.getSeconds(), fecha.getNanos()), request.getUbicacion()));
        });
    }

    @Override
    public void cancelarEvento(CancelarEventoRequest request, StreamObserver<Evento> observer) {
        responder("CancelarEvento", observer, () -> aProto(catalogo.cancelar(request.getId())));
    }

    private static StatusRuntimeException invalido(String mensaje) {
        return Status.INVALID_ARGUMENT.withDescription(mensaje).asRuntimeException();
    }

    private static Evento aProto(ticketera.catalogo.domain.Evento evento) {
        return Evento.newBuilder().setId(evento.id().toString()).setNombre(evento.nombre())
                .setDescripcion(evento.descripcion()).setUbicacion(evento.ubicacion())
                .setFecha(Timestamp.newBuilder().setSeconds(evento.fecha().getEpochSecond())
                        .setNanos(evento.fecha().getNano()))
                .setEstado(ticketera.catalogo.v1.EstadoEvento.valueOf(evento.estado().name())).build();
    }

    private static <T> void responder(String metodo, StreamObserver<T> observer, Supplier<T> operacion) {
        final T respuesta;
        try {
            respuesta = operacion.get();
        } catch (EventoNoEncontradoException e) {
            observer.onError(Status.NOT_FOUND.withDescription("Evento inexistente").asRuntimeException());
            return;
        } catch (IllegalArgumentException e) {
            observer.onError(Status.INVALID_ARGUMENT.withDescription("Datos de entrada invalidos").asRuntimeException());
            return;
        } catch (StatusRuntimeException e) {
            observer.onError(e);
            return;
        } catch (TransientDataAccessException | DataAccessResourceFailureException e) {
            LOG.warn("metodo={} codigo=UNAVAILABLE", metodo);
            observer.onError(Status.UNAVAILABLE.withDescription("Almacenamiento no disponible").asRuntimeException());
            return;
        } catch (DataAccessException e) {
            LOG.error("metodo={} codigo=INTERNAL tipo={}", metodo, e.getClass().getSimpleName());
            observer.onError(Status.INTERNAL.withDescription("Error de almacenamiento").asRuntimeException());
            return;
        } catch (RuntimeException e) {
            LOG.error("metodo={} codigo=INTERNAL tipo={}", metodo, e.getClass().getSimpleName());
            observer.onError(Status.INTERNAL.withDescription("Error interno").asRuntimeException());
            return;
        }
        observer.onNext(respuesta);
        observer.onCompleted();
    }
}
