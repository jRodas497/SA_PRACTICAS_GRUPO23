package ticketera.ordenes;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.net.ServerSocket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.concurrent.TimeUnit;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.context.ConfigurableApplicationContext;
import org.springframework.grpc.server.lifecycle.GrpcServerLifecycle;

import io.grpc.Grpc;
import io.grpc.InsecureChannelCredentials;
import io.grpc.ManagedChannel;
import io.grpc.Metadata;
import io.grpc.Server;
import io.grpc.ServerBuilder;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.health.v1.HealthCheckRequest;
import io.grpc.health.v1.HealthCheckResponse.ServingStatus;
import io.grpc.health.v1.HealthGrpc;
import io.grpc.stub.MetadataUtils;
import ticketera.ordenes.grpc.InterceptorDeComprador;
import ticketera.ordenes.prueba.InventarioFalso;
import ticketera.v1.CrearOrdenRequest;
import ticketera.v1.OrdenesServiceGrpc;

/**
 * ArranqueTest levanta la aplicación real con un Inventario falso en un puerto TCP y Kafka inalcanzable, y revisa la
 * salud gRPC estándar, el puerto de métricas, los logs JSON y la metadata que recibe Inventario
 */
@ExtendWith(OutputCaptureExtension.class)
class ArranqueTest {

    /** HTTP consulta el puerto de métricas */
    private static final HttpClient HTTP = HttpClient.newHttpClient();

    /** INVENTARIO es el Inventario falso que atiende por TCP */
    private static final InventarioFalso INVENTARIO = new InventarioFalso();

    /** servidorInventario expone el falso en un puerto libre */
    private static Server servidorInventario;

    /** contexto es la aplicación completa */
    private static ConfigurableApplicationContext contexto;

    /** canal es el canal hacia el puerto gRPC de Órdenes */
    private static ManagedChannel canal;

    /** puertoMetricas es el puerto HTTP de /actuator/prometheus */
    private static int puertoMetricas;

    /** arrancar levanta Inventario falso y la aplicación con la configuración por entorno */
    @BeforeAll
    static void arrancar() throws Exception {
        servidorInventario = ServerBuilder.forPort(0).addService(INVENTARIO.definicion()).build().start();
        puertoMetricas = puertoLibre();
        contexto = new SpringApplicationBuilder(OrdenesApplication.class).run(
                "--GRPC_PORT=0",
                "--METRICAS_PORT=" + puertoMetricas,
                "--KAFKA_BOOTSTRAP_SERVERS=127.0.0.1:1",
                "--SCHEMA_REGISTRY_URL=mock://arranque",
                "--ESPERA_CONFIRMACION=1s",
                "--INVENTARIO_ADDR=127.0.0.1:" + servidorInventario.getPort());
        canal = Grpc.newChannelBuilderForAddress("127.0.0.1", contexto.getBean(GrpcServerLifecycle.class).getPort(),
                InsecureChannelCredentials.create()).build();
    }

    /** detener cierra el canal, la aplicación y el falso */
    @AfterAll
    static void detener() throws Exception {
        canal.shutdownNow();
        contexto.close();
        servidorInventario.shutdownNow().awaitTermination(5, TimeUnit.SECONDS);
    }

    /** puertoLibre pide al sistema un puerto TCP sin usar */
    private static int puertoLibre() throws Exception {
        try (ServerSocket socket = new ServerSocket(0)) {
            return socket.getLocalPort();
        }
    }

    /** pedir hace un GET al puerto de métricas */
    private static HttpResponse<String> pedir(String ruta) throws Exception {
        return HTTP.send(HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + puertoMetricas + ruta)).build(),
                HttpResponse.BodyHandlers.ofString());
    }

    /** laSaludEstandarRespondeServing usa el servicio vacío, como la sonda gRPC del Deployment */
    @Test
    void laSaludEstandarRespondeServing() {
        ServingStatus estado = HealthGrpc.newBlockingStub(canal).withDeadlineAfter(5, TimeUnit.SECONDS)
                .check(HealthCheckRequest.newBuilder().setService("").build()).getStatus();

        assertThat(estado).isEqualTo(ServingStatus.SERVING);
    }

    /** elPuertoDeMetricasPublicaLasSeriesDelContrato revisa nombres, etiqueta service y que no hay otras rutas */
    @Test
    void elPuertoDeMetricasPublicaLasSeriesDelContrato() throws Exception {
        HttpResponse<String> respuesta = pedir("/actuator/prometheus");

        assertThat(respuesta.statusCode()).isEqualTo(200);
        assertThat(respuesta.body())
                .contains("ticketera_orders_created_total{service=\"ordenes\"}")
                .contains("jvm_memory_used_bytes")
                .doesNotContain("grpc_server")
                .doesNotContain("ticketera_orders_total");
        assertThat(pedir("/actuator/health").statusCode()).isEqualTo(404);
    }

    /** unaCompraConKafkaCaidoDejaTrazaLogsYMetricas comprueba la metadata hacia Inventario y el log JSON */
    @Test
    void unaCompraConKafkaCaidoDejaTrazaLogsYMetricas(CapturedOutput salida) throws Exception {
        Metadata cabeceras = new Metadata();
        cabeceras.put(InterceptorDeComprador.CABECERA, "ana");
        CrearOrdenRequest compra = CrearOrdenRequest.newBuilder()
                .setEventoId("28034012-fc1d-45dd-b034-1b324758f0dc")
                .setAsiento("b681796d-f802-6bbd-6bd6-e80c50db6ed7")
                .setMonto(35000).setMoneda("GTQ").setIdempotencyKey("arranque-0001").build();

        assertThatThrownBy(() -> OrdenesServiceGrpc.newBlockingStub(canal)
                .withInterceptors(MetadataUtils.newAttachHeadersInterceptor(cabeceras))
                .withDeadlineAfter(20, TimeUnit.SECONDS).crearOrden(compra))
                .isInstanceOfSatisfying(StatusRuntimeException.class, e -> assertThat(e.getStatus().getCode())
                        .isIn(Status.Code.UNAVAILABLE, Status.Code.FAILED_PRECONDITION));

        InventarioFalso.Llamada llamada = INVENTARIO.llamadas.getLast();
        assertThat(llamada.comprador()).isEqualTo("ana");
        assertThat(llamada.peticion().getRequestId()).isEqualTo("arranque-0001");
        assertThat(llamada.traceparent()).matches("00-[0-9a-f]{32}-[0-9a-f]{16}-0[0-9a-f]");
        String traceId = llamada.traceparent().split("-")[1];
        assertThat(salida.getOut().lines().filter(l -> l.contains("\"trace_id\":\"" + traceId + "\"")))
                .isNotEmpty()
                .allSatisfy(l -> assertThat(l).startsWith("{").contains("\"service\":\"ordenes\"")
                        .contains("\"level\":"));
        assertThat(pedir("/actuator/prometheus").body())
                .contains("method=\"CrearOrden\"")
                .doesNotContain("ReservarAsiento")
                .contains("le=\"0.005\"").contains("le=\"10.0\"");
    }
}
