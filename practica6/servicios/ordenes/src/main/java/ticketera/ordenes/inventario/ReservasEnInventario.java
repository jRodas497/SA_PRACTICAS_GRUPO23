package ticketera.ordenes.inventario;

import java.time.Duration;
import java.time.Instant;
import java.util.concurrent.TimeUnit;

import com.google.protobuf.Timestamp;

import io.grpc.Channel;
import io.grpc.Metadata;
import io.grpc.StatusRuntimeException;
import io.grpc.stub.MetadataUtils;
import ticketera.ordenes.aplicacion.ReservaFallidaException;
import ticketera.ordenes.aplicacion.ReservasDeInventario;
import ticketera.v1.InventarioServiceGrpc;
import ticketera.v1.InventarioServiceGrpc.InventarioServiceBlockingStub;
import ticketera.v1.ReservarAsientoRequest;
import ticketera.v1.ReservarAsientoResponse;

/**
 * ReservasEnInventario llama a ticketera.v1.InventarioService/ReservarAsiento con el comprador en x-comprador-id y un
 * plazo propio. El span CLIENT y el traceparent de la metadata los pone el interceptor del canal
 */
public class ReservasEnInventario implements ReservasDeInventario {

    /** COMPRADOR es la metadata con la que Inventario identifica al comprador cuando corre sin Keycloak */
    public static final Metadata.Key<String> COMPRADOR =
            Metadata.Key.of("x-comprador-id", Metadata.ASCII_STRING_MARSHALLER);

    private final InventarioServiceBlockingStub stub;
    private final Duration plazo;

    /** ReservasEnInventario recibe el canal ya instrumentado y el plazo de cada llamada */
    public ReservasEnInventario(Channel canal, Duration plazo) {
        this.stub = InventarioServiceGrpc.newBlockingStub(canal);
        this.plazo = plazo;
    }

    /** reservar devuelve la reserva o lanza ReservaFallidaException con el estado exacto de Inventario */
    @Override
    public Reserva reservar(String eventoId, String asientoId, String requestId, String compradorId) {
        Metadata cabeceras = new Metadata();
        cabeceras.put(COMPRADOR, compradorId);
        ReservarAsientoRequest peticion = ReservarAsientoRequest.newBuilder()
                .setEventoId(eventoId)
                .setAsientoId(asientoId)
                .setRequestId(requestId)
                .build();
        try {
            ReservarAsientoResponse respuesta = stub
                    .withInterceptors(MetadataUtils.newAttachHeadersInterceptor(cabeceras))
                    .withDeadlineAfter(plazo.toMillis(), TimeUnit.MILLISECONDS)
                    .reservarAsiento(peticion);
            return new Reserva(respuesta.getReservaId(), instante(respuesta.getExpiresAt()));
        } catch (StatusRuntimeException falla) {
            throw new ReservaFallidaException(falla.getStatus(), falla.getTrailers(), falla);
        }
    }

    /** instante convierte el Timestamp de Protobuf en Instant */
    private static Instant instante(Timestamp marca) {
        return Instant.ofEpochSecond(marca.getSeconds(), marca.getNanos());
    }
}
