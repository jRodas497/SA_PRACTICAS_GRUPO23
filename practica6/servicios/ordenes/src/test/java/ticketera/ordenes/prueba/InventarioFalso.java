package ticketera.ordenes.prueba;

import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;

import com.google.protobuf.Any;
import com.google.protobuf.Timestamp;
import com.google.rpc.Code;
import com.google.rpc.ErrorInfo;

import io.grpc.Context;
import io.grpc.Contexts;
import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;
import io.grpc.ServerInterceptors;
import io.grpc.ServerServiceDefinition;
import io.grpc.protobuf.StatusProto;
import io.grpc.stub.StreamObserver;
import ticketera.v1.EstadoReserva;
import ticketera.v1.InventarioServiceGrpc;
import ticketera.v1.ReservarAsientoRequest;
import ticketera.v1.ReservarAsientoResponse;

/**
 * InventarioFalso imita ReservarAsiento de Inventario: es idempotente por comprador y request_id, responde
 * FAILED_PRECONDITION con ASIENTO_NO_DISPONIBLE para un asiento ocupado y guarda la metadata de cada llamada
 */
public final class InventarioFalso extends InventarioServiceGrpc.InventarioServiceImplBase {

    /** TRACEPARENT es la metadata W3C que escribe el cliente instrumentado */
    public static final Metadata.Key<String> TRACEPARENT =
            Metadata.Key.of("traceparent", Metadata.ASCII_STRING_MARSHALLER);

    /** COMPRADOR es la metadata del comprador */
    public static final Metadata.Key<String> COMPRADOR =
            Metadata.Key.of("x-comprador-id", Metadata.ASCII_STRING_MARSHALLER);

    /** CABECERAS es la clave del contexto con la metadata de la llamada en curso */
    private static final Context.Key<Metadata> CABECERAS = Context.key("cabeceras");

    /** llamadas guarda cada petición con su metadata, en orden de llegada */
    public final List<Llamada> llamadas = new CopyOnWriteArrayList<>();

    private final Map<String, String> reservas = new ConcurrentHashMap<>();
    private final Set<String> ocupados = ConcurrentHashMap.newKeySet();
    private volatile Duration demora = Duration.ZERO;

    /** Llamada es una petición recibida con su metadata */
    public record Llamada(ReservarAsientoRequest peticion, Metadata cabeceras) {

        /** comprador devuelve el x-comprador-id que llegó */
        public String comprador() {
            return cabeceras.get(COMPRADOR);
        }

        /** traceparent devuelve el traceparent que llegó */
        public String traceparent() {
            return cabeceras.get(TRACEPARENT);
        }
    }

    /** definicion devuelve el servicio con el interceptor que guarda la metadata */
    public ServerServiceDefinition definicion() {
        return ServerInterceptors.intercept(this, new ServerInterceptor() {
            /** interceptCall deja la metadata en el contexto de la llamada */
            @Override
            public <S, R> ServerCall.Listener<S> interceptCall(
                    ServerCall<S, R> llamada, Metadata cabeceras, ServerCallHandler<S, R> siguiente) {
                return Contexts.interceptCall(Context.current().withValue(CABECERAS, cabeceras), llamada, cabeceras,
                        siguiente);
            }
        });
    }

    /** ocupar marca un asiento como reservado por otro comprador */
    public void ocupar(String asientoId) {
        ocupados.add(asientoId);
    }

    /** demorar hace que cada reserva tarde esa duración */
    public void demorar(Duration duracion) {
        demora = duracion;
    }

    /** reservarAsiento responde como Inventario */
    @Override
    public void reservarAsiento(ReservarAsientoRequest peticion, StreamObserver<ReservarAsientoResponse> respuesta) {
        Metadata cabeceras = CABECERAS.get();
        llamadas.add(new Llamada(peticion, cabeceras));
        dormir();
        String clave = cabeceras.get(COMPRADOR) + "|" + peticion.getRequestId();
        if (!reservas.containsKey(clave) && ocupados.contains(peticion.getAsientoId())) {
            respuesta.onError(StatusProto.toStatusRuntimeException(com.google.rpc.Status.newBuilder()
                    .setCode(Code.FAILED_PRECONDITION.getNumber())
                    .setMessage("el asiento " + peticion.getAsientoId() + " no está disponible")
                    .addDetails(Any.pack(ErrorInfo.newBuilder()
                            .setDomain("ticketera.v1").setReason("ASIENTO_NO_DISPONIBLE").build()))
                    .build()));
            return;
        }
        String reservaId = reservas.computeIfAbsent(clave, c -> UUID.randomUUID().toString());
        Instant vence = Instant.now().plus(Duration.ofMinutes(10));
        respuesta.onNext(ReservarAsientoResponse.newBuilder()
                .setReservaId(reservaId)
                .setExpiresAt(Timestamp.newBuilder().setSeconds(vence.getEpochSecond()))
                .setEstado(EstadoReserva.ESTADO_RESERVA_ACTIVA)
                .build());
        respuesta.onCompleted();
    }

    /** dormir aplica la demora configurada */
    private void dormir() {
        try {
            Thread.sleep(demora.toMillis());
        } catch (InterruptedException interrumpida) {
            Thread.currentThread().interrupt();
        }
    }
}
