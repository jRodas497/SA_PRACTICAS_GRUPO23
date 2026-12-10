package gt.usac.sa.benchmark.grpc;

import gt.usac.sa.benchmark.data.EventoDato;
import gt.usac.sa.benchmark.data.EventosMemoria;
import gt.usac.sa.ticketera.v1.Evento;
import gt.usac.sa.ticketera.v1.EventoServiceGrpc;
import gt.usac.sa.ticketera.v1.ListarEventosRequest;
import gt.usac.sa.ticketera.v1.ListarEventosResponse;
import gt.usac.sa.ticketera.v1.ObtenerEventoRequest;
import io.grpc.Status;
import io.grpc.stub.StreamObserver;
import org.springframework.stereotype.Service;

/**
 * Métodos gRPC del contrato. Igual que Go y Rust: valida el ID, consulta el índice en memoria
 * y construye un mensaje nuevo por respuesta. Sin logs por solicitud, sin caché ni retrasos.
 */
@Service
public class EventoGrpcService extends EventoServiceGrpc.EventoServiceImplBase {
    private final EventosMemoria eventos;

    public EventoGrpcService(EventosMemoria eventos) {
        this.eventos = eventos;
    }

    @Override
    public void obtenerEvento(ObtenerEventoRequest solicitud, StreamObserver<Evento> respuesta) {
        String id = solicitud.getId();
        if (id.isEmpty()) {
            respuesta.onError(Status.INVALID_ARGUMENT.withDescription("el id es obligatorio").asRuntimeException());
            return;
        }
        var evento = eventos.obtener(id);
        if (evento.isEmpty()) {
            respuesta.onError(Status.NOT_FOUND
                    .withDescription("no existe un evento con el id \"" + id + "\"").asRuntimeException());
            return;
        }
        respuesta.onNext(aMensaje(evento.get()));
        respuesta.onCompleted();
    }

    @Override
    public void listarEventos(ListarEventosRequest solicitud, StreamObserver<ListarEventosResponse> respuesta) {
        var lista = ListarEventosResponse.newBuilder();
        for (EventoDato evento : eventos.primeros50()) lista.addEventos(aMensaje(evento));
        respuesta.onNext(lista.build());
        respuesta.onCompleted();
    }

    private static Evento aMensaje(EventoDato evento) {
        return Evento.newBuilder()
                .setId(evento.id())
                .setNombre(evento.nombre())
                .setDescripcion(evento.descripcion())
                .setFecha(evento.fecha())
                .setUbicacion(evento.ubicacion())
                .build();
    }
}
