package ticketera.ordenes.duplicados;

import static org.assertj.core.api.Assertions.assertThat;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;

import org.apache.avro.generic.GenericRecord;
import org.apache.kafka.clients.producer.MockProducer;
import org.apache.kafka.clients.producer.Producer;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import io.confluent.kafka.schemaregistry.avro.AvroSchema;
import io.confluent.kafka.schemaregistry.testutil.MockSchemaRegistry;
import io.confluent.kafka.serializers.KafkaAvroSerializer;
import ticketera.ordenes.dominio.OrdenCreada;
import ticketera.ordenes.kafka.OrdenCreadaAvro;

// Punto de entrada con MockProducer y el KafkaAvroSerializer real contra un Registry en memoria: sin broker
class HerramientaDuplicadosTest {

    private static final String CLAVE = "idem-prueba-0001";
    private static final String ORDEN_ID = OrdenCreada.ordenIdPara(CLAVE);

    private final String alcance = "duplicados-" + UUID.randomUUID();
    private final Map<String, String> entorno = new HashMap<>(
            Map.of("KAFKA_BOOTSTRAP_SERVERS", "127.0.0.1:1", "SCHEMA_REGISTRY_URL", "mock://" + alcance));
    private final ByteArrayOutputStream salida = new ByteArrayOutputStream();
    private final ByteArrayOutputStream errores = new ByteArrayOutputStream();
    private Map<String, Object> propiedades;
    private MockProducer<String, Object> productor;

    @AfterEach
    void limpiar() {
        MockSchemaRegistry.dropScope(alcance);
    }

    @Test
    void publica100VecesElMismoRegistroConOrdenIdComoClaveEImprimeElJson() throws Exception {
        registrar(1);

        int codigo = ejecutar("--idempotency-key", CLAVE);

        assertThat(codigo).isZero();
        assertThat(salida.toString(StandardCharsets.UTF_8)).isEqualTo("{\"ordenId\":\"" + ORDEN_ID + "\","
                + "\"idempotencyKey\":\"" + CLAVE + "\",\"enviados\":100,\"confirmados\":100,\"particion\":0,"
                + "\"offsetInicial\":0,\"offsetFinal\":99}" + System.lineSeparator());
        Object primero = productor.history().get(0).value();
        assertThat(productor.history()).hasSize(100).allSatisfy(registro -> {
            assertThat(registro.key()).isEqualTo(ORDEN_ID);
            assertThat(registro.value()).isEqualTo(primero);
        });
    }

    // Misma configuración idempotente que el servidor (T13); solo cambia el client.id para distinguirla en Kafka
    @Test
    void usaElProductorIdempotenteConAcksAll() throws Exception {
        registrar(1);

        ejecutar("--veces", "1");

        assertThat(propiedades).containsEntry("enable.idempotence", true).containsEntry("acks", "all")
                .containsEntry("client.id", "publicador-duplicados").containsEntry("auto.register.schemas", false);
    }

    @Test
    void conOrdenEsquemaVersion2EscribeV2ConMetodoPago() throws Exception {
        registrar(1);
        registrar(2);
        entorno.put("ORDEN_ESQUEMA_VERSION", "2");

        assertThat(ejecutar("--veces", "3")).isZero();

        GenericRecord valor = (GenericRecord) productor.history().get(0).value();
        assertThat(valor.getSchema()).isEqualTo(OrdenCreadaAvro.esquema(2));
        assertThat(valor.get("metodoPago")).hasToString("TARJETA");
    }

    @Test
    void esquemaNoRegistradoSale1SinPublicar() {
        int codigo = ejecutar("--idempotency-key", CLAVE);

        assertThat(codigo).isEqualTo(1);
        assertThat(salida.toString(StandardCharsets.UTF_8))
                .contains("\"enviados\":1,\"confirmados\":0").contains("\"error\":\"ESQUEMA_NO_REGISTRADO: ");
        assertThat(errores.toString(StandardCharsets.UTF_8))
                .contains("Se detuvo en el envío 1 de 100 con 0 confirmados: ESQUEMA_NO_REGISTRADO");
        assertThat(productor.history()).isEmpty();
    }

    @Test
    void sinKafkaBootstrapServersSale2SinCrearElProductor() {
        entorno.remove("KAFKA_BOOTSTRAP_SERVERS");

        assertThat(ejecutar()).isEqualTo(2);
        assertThat(errores.toString(StandardCharsets.UTF_8)).contains("Falta la variable KAFKA_BOOTSTRAP_SERVERS");
        assertThat(productor).isNull();
        assertThat(salida.size()).isZero();
    }

    @Test
    void opcionOClaveInvalidaSale2ConElUso() {
        assertThat(ejecutar("--veces", "0")).isEqualTo(2);
        assertThat(ejecutar("--idempotency-key", "corta")).isEqualTo(2);

        assertThat(errores.toString(StandardCharsets.UTF_8)).contains("--veces: debe ser un entero de 1 a 1000")
                .contains("idempotency_key:").contains(HerramientaDuplicados.USO);
        assertThat(salida.size()).isZero();
    }

    @Test
    void ayudaImprimeElUsoYSale0() {
        assertThat(ejecutar("--ayuda")).isZero();
        assertThat(salida.toString(StandardCharsets.UTF_8)).contains(HerramientaDuplicados.USO);
    }

    private int registrar(int version) throws Exception {
        return MockSchemaRegistry.getClientForScope(alcance)
                .register("ordenes.creadas-value", new AvroSchema(OrdenCreadaAvro.esquema(version)));
    }

    private int ejecutar(String... args) {
        return HerramientaDuplicados.ejecutar(args, entorno, this::crearProductor, Clock.systemUTC(),
                new PrintStream(salida, true, StandardCharsets.UTF_8),
                new PrintStream(errores, true, StandardCharsets.UTF_8));
    }

    private Producer<String, Object> crearProductor(Map<String, Object> props) {
        propiedades = props;
        KafkaAvroSerializer serializador = new KafkaAvroSerializer();
        serializador.configure(props, false);
        productor = new MockProducer<>(true, null, new StringSerializer(), serializador);
        return productor;
    }
}
