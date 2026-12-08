package gt.usac.sa.benchmark;

import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import gt.usac.sa.ticketera.v1.EventoServiceGrpc;
import gt.usac.sa.ticketera.v1.ListarEventosRequest;
import gt.usac.sa.ticketera.v1.ObtenerEventoRequest;
import io.grpc.ManagedChannel;
import io.grpc.ManagedChannelBuilder;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.health.v1.HealthCheckRequest;
import io.grpc.health.v1.HealthCheckResponse.ServingStatus;
import io.grpc.health.v1.HealthGrpc;
import io.grpc.reflection.v1.ServerReflectionGrpc;
import io.grpc.reflection.v1.ServerReflectionRequest;
import io.grpc.stub.StreamObserver;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestInstance;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.event.EventListener;
import org.springframework.grpc.server.lifecycle.GrpcServerStartedEvent;

import static org.junit.jupiter.api.Assertions.*;

/**
 * Levanta la aplicación completa en un puerto libre y la consulta por red, como lo harán
 * ghz, k6 y la sonda de salud. Cubre los casos 1-10 de docs/contrato.md.
 */
@SpringBootTest(properties = {"spring.grpc.server.port=0", "benchmark.eventos.path=../../data/eventos.json"})
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class ServidorGrpcTest {
    @Autowired PuertoAsignado puerto;
    private ManagedChannel canal;

    @BeforeAll
    void conectar() {
        canal = ManagedChannelBuilder.forAddress("localhost", puerto.valor.get()).usePlaintext().build();
    }

    @AfterAll
    void cerrar() throws InterruptedException {
        canal.shutdownNow().awaitTermination(5, TimeUnit.SECONDS);
    }

    @Test
    void atiendeAmbosRpcPorRed() {
        var eventos = EventoServiceGrpc.newBlockingStub(canal);
        assertEquals("EVT-0001", eventos.obtenerEvento(id("EVT-0001")).getId());
        assertEquals("EVT-1000", eventos.obtenerEvento(id("EVT-1000")).getId());
        var lista = eventos.listarEventos(ListarEventosRequest.getDefaultInstance()).getEventosList();
        assertEquals(50, lista.size());
        assertEquals("EVT-0050", lista.getLast().getId());
    }

    @Test
    void devuelveLosCodigosDeErrorAcordados() {
        var eventos = EventoServiceGrpc.newBlockingStub(canal);
        assertEquals(Status.Code.INVALID_ARGUMENT, codigo(() -> eventos.obtenerEvento(id(""))));
        assertEquals(Status.Code.NOT_FOUND, codigo(() -> eventos.obtenerEvento(id("NO-EXISTE"))));
        assertEquals(Status.Code.NOT_FOUND, codigo(() -> eventos.obtenerEvento(id("evt-0001"))));
        assertEquals(Status.Code.NOT_FOUND, codigo(() -> eventos.obtenerEvento(id("EVT-1001"))));
    }

    @Test
    void saludEstandarResponde() {
        var salud = HealthGrpc.newBlockingStub(canal);
        assertEquals(ServingStatus.SERVING, salud.check(servicio("")).getStatus());
        assertEquals(ServingStatus.SERVING, salud.check(servicio("ticketera.v1.EventoService")).getStatus());
        assertEquals(Status.Code.NOT_FOUND, codigo(() -> salud.check(servicio("otro"))));
    }

    @Test
    void noExponeReflexionComoLasOtrasImplementaciones() throws InterruptedException {
        var error = new java.util.concurrent.CompletableFuture<Throwable>();
        var llamada = ServerReflectionGrpc.newStub(canal).serverReflectionInfo(new StreamObserver<>() {
            @Override public void onNext(io.grpc.reflection.v1.ServerReflectionResponse r) { }
            @Override public void onError(Throwable t) { error.complete(t); }
            @Override public void onCompleted() { error.complete(null); }
        });
        llamada.onNext(ServerReflectionRequest.newBuilder().setListServices("").build());
        llamada.onCompleted();
        var excepcion = assertInstanceOf(StatusRuntimeException.class, error.orTimeout(5, TimeUnit.SECONDS).join());
        assertEquals(Status.Code.UNIMPLEMENTED, excepcion.getStatus().getCode());
    }

    @Test
    void noArrancaSiElDatasetNoExiste() {
        assertThrows(Exception.class, () -> SpringApplication.run(EventosApplication.class,
                "--spring.grpc.server.port=0", "--benchmark.eventos.path=../../data/no-existe.json").close());
    }

    private static ObtenerEventoRequest id(String valor) {
        return ObtenerEventoRequest.newBuilder().setId(valor).build();
    }

    private static HealthCheckRequest servicio(String nombre) {
        return HealthCheckRequest.newBuilder().setService(nombre).build();
    }

    private static Status.Code codigo(Runnable llamada) {
        return assertThrows(StatusRuntimeException.class, llamada::run).getStatus().getCode();
    }

    /** Captura el puerto real cuando el servidor gRPC empieza a escuchar. */
    static final class PuertoAsignado {
        final AtomicInteger valor = new AtomicInteger();

        @EventListener
        void alIniciar(GrpcServerStartedEvent evento) {
            valor.set(evento.getPort());
        }
    }

    @TestConfiguration
    static class Configuracion {
        @Bean PuertoAsignado puertoAsignado() { return new PuertoAsignado(); }
    }
}
