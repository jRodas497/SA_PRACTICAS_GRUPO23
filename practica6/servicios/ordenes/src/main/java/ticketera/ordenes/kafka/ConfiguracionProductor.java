package ticketera.ordenes.kafka;

import java.time.Duration;
import java.util.HashMap;
import java.util.Map;

import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.common.serialization.StringSerializer;

import io.confluent.kafka.serializers.KafkaAvroSerializer;

/** ConfiguracionProductor arma el productor idempotente con acks=all y el serializador Avro de Confluent */
public final class ConfiguracionProductor {

    /** SOLICITUD_MAXIMA_MS es el tope de request.timeout.ms y max.block.ms */
    private static final long SOLICITUD_MAXIMA_MS = 5_000;

    /** ConfiguracionProductor es privado porque la clase solo tiene métodos estáticos */
    private ConfiguracionProductor() {
    }

    /** propiedades devuelve la configuración; el Registry solo se consulta, nunca se registra un esquema */
    public static Map<String, Object> propiedades(String bootstrap, String registryUrl, Duration espera) {
        long entregaMs = espera.toMillis();
        long solicitudMs = Math.min(SOLICITUD_MAXIMA_MS, entregaMs / 2);
        Map<String, Object> p = new HashMap<>();
        p.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        p.put(ProducerConfig.CLIENT_ID_CONFIG, "ordenes");
        p.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class);
        p.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, KafkaAvroSerializer.class);
        p.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, true);
        p.put(ProducerConfig.ACKS_CONFIG, "all");
        p.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        p.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);
        p.put(ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG, (int) entregaMs);
        p.put(ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG, (int) solicitudMs);
        p.put(ProducerConfig.MAX_BLOCK_MS_CONFIG, solicitudMs);
        p.put("schema.registry.url", registryUrl);
        p.put("auto.register.schemas", false);
        p.put("use.latest.version", false);
        return p;
    }
}
