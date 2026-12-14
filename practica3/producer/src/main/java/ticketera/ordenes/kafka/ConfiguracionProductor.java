package ticketera.ordenes.kafka;

import java.time.Duration;
import java.util.HashMap;
import java.util.Map;

import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.common.serialization.StringSerializer;

import io.confluent.kafka.serializers.KafkaAvroSerializer;

// Configuración del productor Kafka. La idempotencia del productor evita que un reintento de red escriba dos
// veces el mismo lote; no evita que CrearOrden se llame dos veces ni reemplaza la deduplicación del consumidor
public final class ConfiguracionProductor {

    private static final long SOLICITUD_MAXIMA_MS = 5_000;

    private ConfiguracionProductor() {
    }

    public static Map<String, Object> propiedades(String bootstrap, String registryUrl, Duration espera) {
        long entregaMs = espera.toMillis();
        // delivery.timeout.ms debe ser >= linger.ms (5 ms por defecto) + request.timeout.ms, o el productor no arranca
        long solicitudMs = Math.min(SOLICITUD_MAXIMA_MS, entregaMs / 2);

        Map<String, Object> p = new HashMap<>();
        p.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap);
        p.put(ProducerConfig.CLIENT_ID_CONFIG, "productor-ordenes");
        p.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class);
        p.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, KafkaAvroSerializer.class);

        // Explícitos aunque Kafka 3+ los traiga por defecto: así un cambio incompatible falla al arrancar
        p.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, true);
        p.put(ProducerConfig.ACKS_CONFIG, "all");
        p.put(ProducerConfig.RETRIES_CONFIG, Integer.MAX_VALUE);
        p.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION, 5);

        // Kafka deja de reintentar cuando CrearOrden deja de esperar; send() no se bloquea más que eso por metadatos
        p.put(ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG, (int) entregaMs);
        p.put(ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG, (int) solicitudMs);
        p.put(ProducerConfig.MAX_BLOCK_MS_CONFIG, solicitudMs);

        // KafkaAvroSerializer: busca el id del esquema en la API compatible con Confluent y no registra nada
        p.put("schema.registry.url", registryUrl);
        p.put("auto.register.schemas", false);
        p.put("use.latest.version", false);
        return p;
    }
}
