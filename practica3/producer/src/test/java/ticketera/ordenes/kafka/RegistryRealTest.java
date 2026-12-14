package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V1;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V2;

import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Map;

import org.apache.avro.Schema;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

import io.confluent.kafka.schemaregistry.client.CachedSchemaRegistryClient;
import io.confluent.kafka.schemaregistry.client.SchemaMetadata;
import io.confluent.kafka.serializers.KafkaAvroSerializer;
import ticketera.ordenes.dominio.OrdenCreada;

// Contra un Registry real con v1 y v2 ya registrados en ordenes.creadas-value. Solo corre con
// mvn test -Dtest=RegistryRealTest -Dticketera.registry.url=http://127.0.0.1:18095/apis/ccompat/v7
@EnabledIfSystemProperty(named = "ticketera.registry.url", matches = ".+")
class RegistryRealTest {

    private static final String SUBJECT = "ordenes.creadas-value";
    private static final String URL = System.getProperty("ticketera.registry.url");

    @ParameterizedTest(name = "OrdenCreada v{0}")
    @CsvSource({"1, orden-creada-v1.bin", "2, orden-creada-v2.bin"})
    void elSerializadorUsaElIdQueAsignoElRegistryYElCuerpoDelFixture(int version, String fixture) throws Exception {
        OrdenCreada evento = version == 1 ? ORDEN_V1 : ORDEN_V2;
        KafkaAvroSerializer serializador = new KafkaAvroSerializer();
        serializador.configure(Map.of("schema.registry.url", URL, "auto.register.schemas", false), false);

        byte[] cable = serializador.serialize("ordenes.creadas", OrdenCreadaAvro.aRegistro(evento, version));

        assertThat(cable[0]).isZero();
        assertThat(ByteBuffer.wrap(cable, 1, 4).getInt()).isEqualTo(idRegistrado(OrdenCreadaAvro.esquema(version)));
        assertThat(Arrays.copyOfRange(cable, 5, cable.length)).isEqualTo(FixturesOrden.cuerpo(fixture));
    }

    // Id que el Registry dio a la versión del subject con este esquema, consultado por otra ruta de la API
    private static int idRegistrado(Schema esquema) throws Exception {
        CachedSchemaRegistryClient cliente = new CachedSchemaRegistryClient(URL, 10);
        for (int version : cliente.getAllVersions(SUBJECT)) {
            SchemaMetadata metadatos = cliente.getSchemaMetadata(SUBJECT, version);
            if (new Schema.Parser().parse(metadatos.getSchema()).equals(esquema)) {
                return metadatos.getId();
            }
        }
        throw new AssertionError("El esquema no está registrado en " + SUBJECT);
    }
}
