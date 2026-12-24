package ticketera.ordenes.prueba;

import java.util.Map;
import java.util.UUID;

import org.apache.kafka.common.header.Headers;
import org.apache.kafka.common.serialization.Serializer;

import io.confluent.kafka.schemaregistry.avro.AvroSchema;
import io.confluent.kafka.schemaregistry.client.SchemaRegistryClient;
import io.confluent.kafka.schemaregistry.testutil.MockSchemaRegistry;
import io.confluent.kafka.serializers.KafkaAvroSerializer;
import ticketera.ordenes.kafka.OrdenCreadaAvro;

/** RegistryEnMemoria es un Registry de Confluent en memoria (mock://) para usar el KafkaAvroSerializer real */
public final class RegistryEnMemoria implements AutoCloseable {

    /** SUBJECT es el subject del valor de ordenes.creadas */
    public static final String SUBJECT = "ordenes.creadas-value";

    private final String alcance = "pruebas-" + UUID.randomUUID();
    private final SchemaRegistryClient cliente = MockSchemaRegistry.getClientForScope(alcance);

    /** registrar registra OrdenCreada v1 o v2 y devuelve el id asignado */
    public int registrar(int version) throws Exception {
        return cliente.register(SUBJECT, new AvroSchema(OrdenCreadaAvro.esquema(version)));
    }

    /** cable devuelve un serializador real que guarda los últimos bytes escritos */
    public BytesEnElCable cable() {
        KafkaAvroSerializer serializador = new KafkaAvroSerializer();
        serializador.configure(Map.of("schema.registry.url", "mock://" + alcance, "auto.register.schemas", false),
                false);
        return new BytesEnElCable(serializador);
    }

    /** close libera el alcance del Registry */
    @Override
    public void close() {
        MockSchemaRegistry.dropScope(alcance);
    }

    /** BytesEnElCable es el serializador real que además guarda los bytes que habrían viajado a Kafka */
    public static final class BytesEnElCable implements Serializer<Object> {

        private final KafkaAvroSerializer real;
        private volatile byte[] ultimo;

        /** BytesEnElCable envuelve el serializador real */
        BytesEnElCable(KafkaAvroSerializer real) {
            this.real = real;
        }

        /** ultimo devuelve los bytes del último valor serializado */
        public byte[] ultimo() {
            return ultimo;
        }

        /** serialize serializa y guarda los bytes */
        @Override
        public byte[] serialize(String topico, Object valor) {
            ultimo = real.serialize(topico, valor);
            return ultimo;
        }

        /** serialize serializa con headers y guarda los bytes */
        @Override
        public byte[] serialize(String topico, Headers cabeceras, Object valor) {
            ultimo = real.serialize(topico, cabeceras, valor);
            return ultimo;
        }
    }
}
