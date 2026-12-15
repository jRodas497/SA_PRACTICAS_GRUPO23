package ticketera.ordenes.kafka;

import java.util.Map;
import java.util.UUID;

import org.apache.kafka.common.header.Headers;
import org.apache.kafka.common.serialization.Serializer;

import io.confluent.kafka.schemaregistry.avro.AvroSchema;
import io.confluent.kafka.schemaregistry.client.SchemaRegistryClient;
import io.confluent.kafka.schemaregistry.testutil.MockSchemaRegistry;
import io.confluent.kafka.serializers.KafkaAvroSerializer;

// Registry de Confluent en memoria (url mock://) para probar el KafkaAvroSerializer real sin Apicurio
final class RegistryEnMemoria implements AutoCloseable {

    static final String SUBJECT = "ordenes.creadas-value";

    private final String alcance = "pruebas-" + UUID.randomUUID();
    private final SchemaRegistryClient cliente = MockSchemaRegistry.getClientForScope(alcance);

    // Registra OrdenCreada v1 o v2 en el subject del tópico y devuelve el id asignado
    int registrar(int version) throws Exception {
        return cliente.register(SUBJECT, new AvroSchema(OrdenCreadaAvro.esquema(version)));
    }

    BytesEnElCable cable() {
        return new BytesEnElCable(serializador("mock://" + alcance));
    }

    // Igual que en producción: no registra esquemas, solo busca el id del que ya está registrado
    static KafkaAvroSerializer serializador(String url) {
        KafkaAvroSerializer serializador = new KafkaAvroSerializer();
        serializador.configure(Map.of("schema.registry.url", url, "auto.register.schemas", false), false);
        return serializador;
    }

    @Override
    public void close() {
        MockSchemaRegistry.dropScope(alcance);
    }

    // Serializador real que además guarda los bytes que habrían viajado a Kafka
    static final class BytesEnElCable implements Serializer<Object> {

        private final KafkaAvroSerializer real;
        byte[] ultimo;

        BytesEnElCable(KafkaAvroSerializer real) {
            this.real = real;
        }

        @Override
        public byte[] serialize(String topico, Object valor) {
            ultimo = real.serialize(topico, valor);
            return ultimo;
        }

        @Override
        public byte[] serialize(String topico, Headers cabeceras, Object valor) {
            ultimo = real.serialize(topico, cabeceras, valor);
            return ultimo;
        }
    }
}
