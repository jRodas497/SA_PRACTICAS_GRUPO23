package gt.usac.sa.benchmark.salud;

import java.util.concurrent.CompletableFuture;

import gt.usac.sa.benchmark.data.EventosMemoria;
import io.grpc.Server;
import io.grpc.health.v1.HealthCheckRequest;
import io.grpc.health.v1.HealthCheckResponse;
import io.grpc.health.v1.HealthCheckResponse.ServingStatus;
import io.grpc.health.v1.HealthGrpc;
import io.grpc.protobuf.services.HealthStatusManager;
import io.grpc.stub.StreamObserver;
import org.junit.jupiter.api.Test;
import org.springframework.grpc.server.lifecycle.GrpcServerLifecycle;
import org.springframework.grpc.server.lifecycle.GrpcServerShutdownEvent;
import org.springframework.grpc.server.lifecycle.GrpcServerStartedEvent;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.Mockito.mock;

/** El estado solo es SERVING entre el inicio y el cierre del servidor gRPC. */
class EstadoDeSaludTest {
    private final HealthStatusManager administrador = new SaludGrpc().administradorDeSalud();
    private final HealthGrpc.AsyncService salud = (HealthGrpc.AsyncService) administrador.getHealthService();

    @Test
    void pasaASERVINGAlEscucharYANOT_SERVINGAlDetenerse() throws Exception {
        assertEquals(ServingStatus.NOT_SERVING, estado(""));
        assertEquals(ServingStatus.NOT_SERVING, estado(SaludGrpc.SERVICIO));

        var componente = new EstadoDeSalud(administrador, new EventosMemoria("../../data/eventos.json"));
        var ciclo = mock(GrpcServerLifecycle.class);
        var servidor = mock(Server.class);
        componente.alEscuchar(new GrpcServerStartedEvent(ciclo, servidor, "0.0.0.0", 50051));
        assertEquals(ServingStatus.SERVING, estado(""));
        assertEquals(ServingStatus.SERVING, estado(SaludGrpc.SERVICIO));

        componente.alDetener(new GrpcServerShutdownEvent(ciclo, servidor));
        assertEquals(ServingStatus.NOT_SERVING, estado(""));
        assertEquals(ServingStatus.NOT_SERVING, estado(SaludGrpc.SERVICIO));
    }

    private ServingStatus estado(String servicio) {
        var resultado = new CompletableFuture<HealthCheckResponse>();
        salud.check(HealthCheckRequest.newBuilder().setService(servicio).build(), new StreamObserver<>() {
            @Override public void onNext(HealthCheckResponse respuesta) { resultado.complete(respuesta); }
            @Override public void onError(Throwable t) { resultado.completeExceptionally(t); }
            @Override public void onCompleted() { }
        });
        return resultado.join().getStatus();
    }
}
