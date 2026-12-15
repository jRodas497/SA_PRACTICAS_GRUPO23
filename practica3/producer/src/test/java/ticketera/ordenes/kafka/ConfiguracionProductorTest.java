package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Duration;
import java.util.HashMap;
import java.util.Map;

import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.common.config.ConfigException;
import org.junit.jupiter.api.Test;

// Lee la configuración como la resuelve el cliente de Kafka (ProducerConfig), no solo el mapa que armamos
class ConfiguracionProductorTest {

    private static final Map<String, Object> PROPIEDADES = ConfiguracionProductor.propiedades(
            "kafka-bootstrap:9092", "http://registry:8080/apis/ccompat/v7", Duration.ofSeconds(10));

    private static final ProducerConfig EFECTIVA = new ProducerConfig(PROPIEDADES);

    @Test
    void idempotenciaDelProductorActiva() {
        assertThat(EFECTIVA.getBoolean(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG)).isTrue();
    }

    // "all" se guarda como -1: el líder confirma cuando todas las réplicas sincronizadas (ISR) tienen el registro
    @Test
    void acksAll() {
        assertThat(EFECTIVA.getString(ProducerConfig.ACKS_CONFIG)).isEqualTo("-1");
    }

    // La idempotencia exige reintentos y como máximo 5 lotes en vuelo por conexión para no desordenar
    @Test
    void reintentosYLotesEnVueloCompatiblesConIdempotencia() {
        assertThat(EFECTIVA.getInt(ProducerConfig.RETRIES_CONFIG)).isPositive();
        assertThat(EFECTIVA.getInt(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION)).isBetween(1, 5);
    }

    // Kafka deja de reintentar al cumplirse delivery.timeout.ms, el mismo tiempo que espera CrearOrden
    @Test
    void tiemposDeEntregaAcotadosYCoherentes() {
        long entrega = EFECTIVA.getInt(ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG);
        long linger = EFECTIVA.getLong(ProducerConfig.LINGER_MS_CONFIG);
        int solicitud = EFECTIVA.getInt(ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG);

        assertThat(entrega).isEqualTo(10_000L);
        assertThat(entrega).isGreaterThanOrEqualTo(linger + solicitud);
        assertThat(EFECTIVA.getLong(ProducerConfig.MAX_BLOCK_MS_CONFIG)).isLessThanOrEqualTo(entrega);
    }

    @Test
    void esperaCortaSigueSiendoUnaConfiguracionValida() {
        ProducerConfig corta = new ProducerConfig(ConfiguracionProductor.propiedades(
                "kafka-bootstrap:9092", "http://registry:8080/apis/ccompat/v7", Duration.ofSeconds(1)));

        assertThat((long) corta.getInt(ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG)).isGreaterThanOrEqualTo(
                corta.getLong(ProducerConfig.LINGER_MS_CONFIG) + corta.getInt(ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG));
    }

    @Test
    void clavesComoTextoYValoresEnAvroSinAutorregistro() {
        assertThat(PROPIEDADES)
                .containsEntry(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG,
                        org.apache.kafka.common.serialization.StringSerializer.class)
                .containsEntry(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG,
                        io.confluent.kafka.serializers.KafkaAvroSerializer.class)
                .containsEntry("schema.registry.url", "http://registry:8080/apis/ccompat/v7")
                .containsEntry("auto.register.schemas", false);
    }

    // Por qué se declara explícita: si alguien baja acks a 1, el productor no arranca en vez de perder la
    // idempotencia en silencio (sin enable.idempotence explícito, Kafka la apagaría sin avisar)
    @Test
    void cambiarAcksSinQuitarLaIdempotenciaImpideArrancar() {
        Map<String, Object> conAcks1 = new HashMap<>(PROPIEDADES);
        conAcks1.put(ProducerConfig.ACKS_CONFIG, "1");

        assertThatThrownBy(() -> new ProducerConfig(conAcks1))
                .isInstanceOf(ConfigException.class)
                .hasMessageContaining("acks");
    }
}
