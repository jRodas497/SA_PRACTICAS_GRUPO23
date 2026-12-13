package ticketera.ordenes.contrato;

import static org.assertj.core.api.Assertions.assertThat;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.stream.Stream;

import org.apache.avro.JsonProperties;
import org.apache.avro.Schema;
import org.apache.avro.SchemaCompatibility;
import org.apache.avro.SchemaCompatibility.SchemaCompatibilityType;
import org.apache.avro.generic.GenericData;
import org.apache.avro.generic.GenericDatumReader;
import org.apache.avro.generic.GenericDatumWriter;
import org.apache.avro.generic.GenericRecord;
import org.apache.avro.io.BinaryEncoder;
import org.apache.avro.io.DecoderFactory;
import org.apache.avro.io.EncoderFactory;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

// Verifica el contrato Avro de schemas/ sin Registry ni Kafka: campos, compatibilidad y bytes de los fixtures
class ContratoAvroTest {

    // Carpeta schemas/ de la práctica; Maven la pasa como propiedad del sistema
    private static final Path ESQUEMAS = Path.of(System.getProperty("ticketera.esquemas.dir", "../schemas"));

    // Con -Dfixtures.regenerar=true se reescriben los .bin en lugar de compararlos
    private static final boolean REGENERAR = Boolean.getBoolean("fixtures.regenerar");

    private static final String NOMBRE_ORDEN = "ticketera.eventos.OrdenCreada";

    private static final List<String> CAMPOS_V1 =
            List.of("ordenId", "eventoId", "asiento", "monto", "moneda", "idempotencyKey", "fecha");

    // Cada esquema se lee con un parser nuevo porque un parser no admite dos tipos con el mismo nombre completo
    private static Schema esquema(String relativo) throws IOException {
        return new Schema.Parser().parse(Files.readString(ESQUEMAS.resolve(relativo)));
    }

    private static List<String> nombres(Schema esquema) {
        return esquema.getFields().stream().map(Schema.Field::name).toList();
    }

    private static GenericRecord desdeJson(Schema esquema, String fixture) throws IOException {
        String json = Files.readString(ESQUEMAS.resolve("fixtures").resolve(fixture));
        return new GenericDatumReader<GenericRecord>(esquema)
                .read(null, DecoderFactory.get().jsonDecoder(esquema, json));
    }

    private static byte[] aBinario(Schema esquema, GenericRecord registro) throws IOException {
        ByteArrayOutputStream salida = new ByteArrayOutputStream();
        BinaryEncoder codificador = EncoderFactory.get().binaryEncoder(salida, null);
        new GenericDatumWriter<GenericRecord>(esquema).write(registro, codificador);
        codificador.flush();
        return salida.toByteArray();
    }

    // Lee bytes escritos con el esquema escritor y los proyecta al esquema lector (resolución de Avro)
    private static GenericRecord leer(byte[] bytes, Schema escritor, Schema lector) throws IOException {
        return new GenericDatumReader<GenericRecord>(escritor, lector)
                .read(null, DecoderFactory.get().binaryDecoder(bytes, null));
    }

    private static byte[] fixtureBinario(String nombre) throws IOException {
        return Files.readAllBytes(ESQUEMAS.resolve("fixtures").resolve(nombre));
    }

    @Test
    void ordenCreadaV1TieneExactamenteLosCamposDelEnunciado() throws IOException {
        Schema v1 = esquema("OrdenCreada-v1.avsc");

        assertThat(v1.getFullName()).isEqualTo(NOMBRE_ORDEN);
        assertThat(nombres(v1)).containsExactlyElementsOf(CAMPOS_V1);
        assertThat(v1.getField("monto").schema().getType()).isEqualTo(Schema.Type.LONG);
    }

    @Test
    void ordenCreadaV2ConservaElNombreYSoloAgregaMetodoPagoOpcional() throws IOException {
        Schema v2 = esquema("OrdenCreada-v2.avsc");
        List<String> esperados = new ArrayList<>(CAMPOS_V1);
        esperados.add("metodoPago");

        assertThat(v2.getFullName()).isEqualTo(NOMBRE_ORDEN);
        assertThat(nombres(v2)).containsExactlyElementsOf(esperados);
        Schema.Field metodoPago = v2.getField("metodoPago");
        assertThat(metodoPago.schema().getTypes()).extracting(Schema::getType)
                .containsExactly(Schema.Type.NULL, Schema.Type.STRING);
        assertThat(metodoPago.defaultVal()).isEqualTo(JsonProperties.NULL_VALUE);
    }

    @Test
    void lectorV2LeeEscritorV1PorqueV2EsBackward() throws IOException {
        var resultado = SchemaCompatibility.checkReaderWriterCompatibility(
                esquema("OrdenCreada-v2.avsc"), esquema("OrdenCreada-v1.avsc"));

        assertThat(resultado.getType()).isEqualTo(SchemaCompatibilityType.COMPATIBLE);
    }

    // BACKWARD no lo garantiza: se prueba aparte porque el consumidor de Pagos se queda con el lector v1
    @Test
    void lectorV1LeeEscritorV2PorqueElCampoNuevoSeDescarta() throws IOException {
        var resultado = SchemaCompatibility.checkReaderWriterCompatibility(
                esquema("OrdenCreada-v1.avsc"), esquema("OrdenCreada-v2.avsc"));

        assertThat(resultado.getType()).isEqualTo(SchemaCompatibilityType.COMPATIBLE);
    }

    @Test
    void montoComoStringRompeBackwardContraV1() throws IOException {
        Schema incompatible = esquema("incompatible/OrdenCreada-monto-string.avsc");

        var resultado = SchemaCompatibility.checkReaderWriterCompatibility(incompatible, esquema("OrdenCreada-v1.avsc"));

        assertThat(incompatible.getFullName()).isEqualTo(NOMBRE_ORDEN);
        assertThat(incompatible.getField("monto").schema().getType()).isEqualTo(Schema.Type.STRING);
        assertThat(resultado.getType()).isEqualTo(SchemaCompatibilityType.INCOMPATIBLE);
    }

    static Stream<Arguments> fixtures() {
        return Stream.of(
                Arguments.of("OrdenCreada-v1.avsc", "orden-creada-v1"),
                Arguments.of("OrdenCreada-v2.avsc", "orden-creada-v2"),
                Arguments.of("PagoProcesado.avsc", "pago-procesado"),
                Arguments.of("OrdenDLQ.avsc", "orden-dlq-cobro"),
                Arguments.of("OrdenDLQ.avsc", "orden-dlq-deserializacion"));
    }

    // El .bin es el cuerpo Avro binario sin la cabecera del Registry; otro lenguaje debe producir los mismos bytes
    @ParameterizedTest(name = "{1}")
    @MethodSource("fixtures")
    void fixtureJsonCodificaALosBytesVersionados(String archivoEsquema, String fixture) throws IOException {
        Schema esquema = esquema(archivoEsquema);
        GenericRecord registro = desdeJson(esquema, fixture + ".json");
        byte[] bytes = aBinario(esquema, registro);
        Path binario = ESQUEMAS.resolve("fixtures").resolve(fixture + ".bin");

        if (REGENERAR) {
            Files.write(binario, bytes);
        }

        assertThat(GenericData.get().validate(esquema, registro)).isTrue();
        assertThat(Files.readAllBytes(binario)).isEqualTo(bytes);
    }

    @Test
    void bytesEscritosConV2SeLeenConLectorV1() throws IOException {
        Schema v1 = esquema("OrdenCreada-v1.avsc");
        Schema v2 = esquema("OrdenCreada-v2.avsc");
        GenericRecord original = desdeJson(v2, "orden-creada-v2.json");

        GenericRecord leido = leer(fixtureBinario("orden-creada-v2.bin"), v2, v1);

        assertThat(leido.getSchema().getField("metodoPago")).isNull();
        for (String campo : CAMPOS_V1) {
            assertThat(leido.get(campo)).as(campo).isEqualTo(original.get(campo));
        }
    }

    @Test
    void bytesEscritosConV1SeLeenConLectorV2YMetodoPagoNulo() throws IOException {
        GenericRecord leido = leer(fixtureBinario("orden-creada-v1.bin"),
                esquema("OrdenCreada-v1.avsc"), esquema("OrdenCreada-v2.avsc"));

        assertThat(leido.get("metodoPago")).isNull();
        assertThat(leido.get("ordenId")).hasToString(
                desdeJson(esquema("OrdenCreada-v1.avsc"), "orden-creada-v1.json").get("ordenId").toString());
    }

    // Los fixtures siguen las reglas de docs/contratos.md para que las pruebas de los demás usen datos válidos
    @ParameterizedTest(name = "{1}")
    @MethodSource("fixtures")
    void fixturesDeOrdenCumplenLasReglasDelContrato(String archivoEsquema, String fixture) throws IOException {
        if (!archivoEsquema.startsWith("OrdenCreada")) {
            return;
        }
        GenericRecord orden = desdeJson(esquema(archivoEsquema), fixture + ".json");
        String clave = orden.get("idempotencyKey").toString();
        String ordenEsperada = UUID.nameUUIDFromBytes(("orden:" + clave).getBytes(StandardCharsets.UTF_8)).toString();

        assertThat(orden.get("ordenId")).hasToString(ordenEsperada);
        assertThat((Long) orden.get("monto")).isPositive();
        assertThat(orden.get("moneda").toString()).matches("[A-Z]{3}");
        assertThat(orden.get("fecha").toString()).matches("\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}\\.\\d{3}Z");
        assertThat(Instant.parse(orden.get("fecha").toString())).isNotNull();
    }
}
