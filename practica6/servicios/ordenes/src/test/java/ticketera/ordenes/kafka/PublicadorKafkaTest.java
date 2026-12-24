package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Arrays;

import org.apache.kafka.clients.producer.MockProducer;
import org.apache.kafka.common.KafkaException;
import org.apache.kafka.common.header.Header;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import io.opentelemetry.api.trace.SpanKind;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.sdk.trace.data.SpanData;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.dominio.OrdenCreada;
import ticketera.ordenes.prueba.RegistryEnMemoria;
import ticketera.ordenes.prueba.RegistryEnMemoria.BytesEnElCable;
import ticketera.ordenes.prueba.TrazasDePrueba;

/** PublicadorKafkaTest usa MockProducer y el serializador Avro real contra el Registry en memoria */
class PublicadorKafkaTest {

    /** TOPICO es el tópico del contrato */
    private static final String TOPICO = "ordenes.creadas";

    /** ORDEN_V1 es el evento de schemas/fixtures/orden-creada-v1.json */
    private static final OrdenCreada ORDEN_V1 = new OrdenCreada("32b724c4-6d8c-34c2-9956-92d58b8418ff",
            "EVT-ESTADIO-0001", "NORTE-F05-12", 35000, "GTQ", "idem-fixture-0001", "2026-12-13T18:00:00.000Z", null);

    private final RegistryEnMemoria registry = new RegistryEnMemoria();
    private final BytesEnElCable cable = registry.cable();
    private final MockProducer<String, Object> productor = new MockProducer<>(true, null, new StringSerializer(), cable);
    private final TrazasDePrueba trazas = new TrazasDePrueba();

    /** limpiar libera el Registry y el SDK */
    @AfterEach
    void limpiar() {
        registry.close();
        trazas.close();
    }

    /** publicador arma el adaptador con el SDK en memoria */
    private PublicadorKafka publicador() {
        return new PublicadorKafka(productor, TOPICO, 1, Duration.ofSeconds(5),
                trazas.sdk().getTracer("prueba"), trazas.sdk().getPropagators().getTextMapPropagator());
    }

    /** publicaConOrdenIdComoClaveYElFormatoDeConfluent compara el cuerpo con el fixture del repositorio */
    @Test
    void publicaConOrdenIdComoClaveYElFormatoDeConfluent() throws Exception {
        int idV1 = registry.registrar(1);

        Publicacion publicacion = publicador().publicar(ORDEN_V1);

        assertThat(publicacion).isEqualTo(new Publicacion(TOPICO, 0, 0, 1));
        assertThat(productor.history()).singleElement().satisfies(r -> assertThat(r.key()).isEqualTo(ORDEN_V1.ordenId()));
        assertThat(cable.ultimo()[0]).isZero();
        assertThat(ByteBuffer.wrap(cable.ultimo(), 1, 4).getInt()).isEqualTo(idV1);
        Path fixture = Path.of(System.getProperty("ticketera.esquemas.dir", "../../schemas"), "fixtures",
                "orden-creada-v1.bin");
        assertThat(Arrays.copyOfRange(cable.ultimo(), 5, cable.ultimo().length)).isEqualTo(Files.readAllBytes(fixture));
    }

    /** escribeElTraceparentDelSpanProducer deja en el header el span PRODUCER como padre */
    @Test
    void escribeElTraceparentDelSpanProducer() throws Exception {
        registry.registrar(1);

        publicador().publicar(ORDEN_V1);

        SpanData envio = trazas.esperarTerminados(1).getFirst();
        Header cabecera = productor.history().getFirst().headers().lastHeader("traceparent");
        String traceparent = new String(cabecera.value(), StandardCharsets.UTF_8);
        assertThat(envio.getKind()).isEqualTo(SpanKind.PRODUCER);
        assertThat(envio.getName()).isEqualTo("send ordenes.creadas");
        assertThat(traceparent).startsWith("00-" + envio.getTraceId() + "-" + envio.getSpanId() + "-");
        assertThat(productor.history().getFirst().headers().headers("traceparent")).hasSize(1);
    }

    /** falloDelBrokerEsSinConfirmacion marca el span en error y permite reintentar */
    @Test
    void falloDelBrokerEsSinConfirmacion() throws Exception {
        registry.registrar(1);
        productor.sendException = new KafkaException("broker caído");

        assertThatThrownBy(() -> publicador().publicar(ORDEN_V1))
                .isInstanceOfSatisfying(PublicacionFallidaException.class,
                        e -> assertThat(e.motivo()).isEqualTo(Motivo.SIN_CONFIRMACION));
        assertThat(trazas.esperarTerminados(1).getFirst().getStatus().getStatusCode()).isEqualTo(StatusCode.ERROR);
    }

    /** esquemaSinRegistrarEsFallaDePrecondicion distingue el 404 del Registry */
    @Test
    void esquemaSinRegistrarEsFallaDePrecondicion() {
        assertThatThrownBy(() -> publicador().publicar(ORDEN_V1))
                .isInstanceOfSatisfying(PublicacionFallidaException.class,
                        e -> assertThat(e.motivo()).isEqualTo(Motivo.ESQUEMA_NO_REGISTRADO));
        assertThat(productor.history()).isEmpty();
    }
}
