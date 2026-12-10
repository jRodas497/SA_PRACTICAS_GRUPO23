package ticketera.catalogo.grpc;

import java.util.UUID;
import java.util.concurrent.TimeUnit;

import com.google.protobuf.Timestamp;
import io.grpc.ManagedChannel;
import io.grpc.ManagedChannelBuilder;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import org.junit.jupiter.api.*;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.grpc.server.lifecycle.GrpcServerLifecycle;
import org.springframework.jdbc.core.simple.JdbcClient;
import ticketera.catalogo.v1.*;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(properties = {"spring.grpc.server.port=0", "catalogo.grpc.enabled=true", "spring.autoconfigure.exclude=org.springframework.boot.grpc.server.autoconfigure.security.GrpcServerSecurityAutoConfiguration,org.springframework.boot.grpc.server.autoconfigure.security.GrpcServerOAuth2ResourceServerAutoConfiguration"})
@EnabledIfEnvironmentVariable(named = "CATALOGO_DB_TEST", matches = "true")
class CatalogoGrpcServiceTest {
    @Autowired GrpcServerLifecycle server;
    @Autowired JdbcClient jdbc;
    ManagedChannel channel;
    ServicioCatalogoGrpc.ServicioCatalogoBlockingStub cliente;

    @BeforeEach
    void preparar() {
        jdbc.sql("DELETE FROM eventos").update();
        channel = ManagedChannelBuilder.forAddress("127.0.0.1", server.getPort()).usePlaintext().build();
        cliente = ServicioCatalogoGrpc.newBlockingStub(channel).withDeadlineAfter(10, TimeUnit.SECONDS);
    }

    @AfterEach
    void limpiar() throws InterruptedException {
        if (channel != null) channel.shutdownNow().awaitTermination(5, TimeUnit.SECONDS);
        jdbc.sql("DELETE FROM eventos").update();
    }

    private CrearEventoRequest.Builder solicitud() {
        return CrearEventoRequest.newBuilder().setNombre("Concierto").setUbicacion("Guatemala")
                .setFecha(Timestamp.newBuilder().setSeconds(1796407200L));
    }

    private void codigo(Status.Code esperado, Runnable llamada) {
        assertEquals(esperado, assertThrows(StatusRuntimeException.class, llamada::run).getStatus().getCode());
    }

    @Test
    void cicloCompletoSobreGrpcYPostgres() {
        assertEquals(0, cliente.listarEventos(ListarEventosRequest.getDefaultInstance()).getEventosCount());
        var creado = cliente.crearEvento(solicitud().build());
        assertDoesNotThrow(() -> UUID.fromString(creado.getId()));
        assertEquals(EstadoEvento.ACTIVO, creado.getEstado());
        assertEquals(creado, cliente.obtenerEvento(ObtenerEventoRequest.newBuilder().setId(creado.getId()).build()));
        var cancelado = cliente.cancelarEvento(CancelarEventoRequest.newBuilder().setId(creado.getId()).build());
        assertEquals(EstadoEvento.CANCELADO, cancelado.getEstado());
        assertEquals(cancelado, cliente.cancelarEvento(CancelarEventoRequest.newBuilder().setId(creado.getId()).build()));
        assertEquals(cancelado, cliente.listarEventos(ListarEventosRequest.getDefaultInstance()).getEventos(0));
    }

    @Test
    void rechazaDatosInvalidosSinEscribir() {
        codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.crearEvento(solicitud().setNombre("  ").build()));
        codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.crearEvento(solicitud().setUbicacion("").build()));
        codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.crearEvento(solicitud().clearFecha().build()));
        codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.crearEvento(solicitud()
                .setFecha(Timestamp.newBuilder().setSeconds(253402300800L)).build()));
        codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.crearEvento(solicitud()
                .setFecha(Timestamp.newBuilder().setNanos(-1)).build()));
        assertEquals(0, cliente.listarEventos(ListarEventosRequest.getDefaultInstance()).getEventosCount());
    }

    @Test
    void distingueIdInvalidoDeEventoInexistente() {
        for (String id : new String[]{"", "no-es-uuid", "1-1-1-1-1"}) {
            codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.obtenerEvento(ObtenerEventoRequest.newBuilder().setId(id).build()));
            codigo(Status.Code.INVALID_ARGUMENT, () -> cliente.cancelarEvento(CancelarEventoRequest.newBuilder().setId(id).build()));
        }
        String id = UUID.randomUUID().toString();
        codigo(Status.Code.NOT_FOUND, () -> cliente.obtenerEvento(ObtenerEventoRequest.newBuilder().setId(id).build()));
        codigo(Status.Code.NOT_FOUND, () -> cliente.cancelarEvento(CancelarEventoRequest.newBuilder().setId(id).build()));
    }
}
