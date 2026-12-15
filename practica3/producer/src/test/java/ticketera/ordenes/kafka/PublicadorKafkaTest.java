package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V1;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V2;

import java.nio.ByteBuffer;
import java.time.Duration;
import java.util.Arrays;

import org.apache.kafka.clients.producer.MockProducer;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.kafka.RegistryEnMemoria.BytesEnElCable;

// Adaptador Kafka con MockProducer (sin broker) y el KafkaAvroSerializer real contra el Registry en memoria
class PublicadorKafkaTest {

    private static final String TOPICO = "ordenes.creadas";
    private static final Duration ESPERA = Duration.ofSeconds(5);

    private final RegistryEnMemoria registry = new RegistryEnMemoria();
    private final BytesEnElCable cable = registry.cable();
    private final MockProducer<String, Object> productor =
            new MockProducer<>(true, null, new StringSerializer(), cable);

    @AfterEach
    void limpiar() {
        registry.close();
    }

    @Test
    void publicaEnElTopicoConOrdenIdComoClaveYDevuelveLaConfirmacion() throws Exception {
        registry.registrar(1);

        Publicacion publicacion = new PublicadorKafka(productor, TOPICO, 1, ESPERA).publicar(ORDEN_V1);

        assertThat(publicacion).isEqualTo(new Publicacion(TOPICO, 0, 0, 1));
        assertThat(productor.history()).singleElement().satisfies(registro -> {
            assertThat(registro.topic()).isEqualTo(TOPICO);
            assertThat(registro.key()).isEqualTo(ORDEN_V1.ordenId());
        });
    }

    // Formato en el cable: 0x00, id del esquema en 4 bytes big-endian y el mismo cuerpo que el fixture
    @Test
    void valorEnElCableEsCeroMasIdDeV1MasLosBytesDelFixture() throws Exception {
        int idV1 = registry.registrar(1);

        new PublicadorKafka(productor, TOPICO, 1, ESPERA).publicar(ORDEN_V1);

        assertThat(cable.ultimo[0]).isZero();
        assertThat(ByteBuffer.wrap(cable.ultimo, 1, 4).getInt()).isEqualTo(idV1);
        assertThat(Arrays.copyOfRange(cable.ultimo, 5, cable.ultimo.length))
                .isEqualTo(FixturesOrden.cuerpo("orden-creada-v1.bin"));
    }

    @Test
    void conVersion2EscribeConElIdDeV2() throws Exception {
        int idV1 = registry.registrar(1);
        int idV2 = registry.registrar(2);

        Publicacion publicacion = new PublicadorKafka(productor, TOPICO, 2, ESPERA).publicar(ORDEN_V2);

        assertThat(idV2).isNotEqualTo(idV1);
        assertThat(publicacion.versionEsquema()).isEqualTo(2);
        assertThat(ByteBuffer.wrap(cable.ultimo, 1, 4).getInt()).isEqualTo(idV2);
        assertThat(Arrays.copyOfRange(cable.ultimo, 5, cable.ultimo.length))
                .isEqualTo(FixturesOrden.cuerpo("orden-creada-v2.bin"));
    }

    // El mismo ordenId siempre va con la misma clave: Kafka lo manda a la misma partición
    @Test
    void reintentoConLaMismaOrdenUsaLaMismaClave() throws Exception {
        registry.registrar(1);
        PublicadorKafka publicador = new PublicadorKafka(productor, TOPICO, 1, ESPERA);

        publicador.publicar(ORDEN_V1);
        publicador.publicar(ORDEN_V1);

        assertThat(productor.history()).extracting("key").containsExactly(ORDEN_V1.ordenId(), ORDEN_V1.ordenId());
    }
}
