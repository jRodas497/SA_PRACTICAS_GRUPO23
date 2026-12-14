package ticketera.ordenes.kafka;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

import org.apache.avro.generic.GenericDatumWriter;
import org.apache.avro.generic.GenericRecord;
import org.apache.avro.io.BinaryEncoder;
import org.apache.avro.io.EncoderFactory;

import ticketera.ordenes.dominio.OrdenCreada;

// Los mismos eventos de schemas/fixtures/orden-creada-v1.json y -v2.json, como objetos del productor
final class FixturesOrden {

    static final OrdenCreada ORDEN_V1 = new OrdenCreada("32b724c4-6d8c-34c2-9956-92d58b8418ff", "EVT-ESTADIO-0001",
            "NORTE-F05-12", 35000, "GTQ", "idem-fixture-0001", "2026-12-13T18:00:00.000Z", null);

    static final OrdenCreada ORDEN_V2 = new OrdenCreada("9653e098-6060-32fc-ba6d-9e06276ecedc", "EVT-ESTADIO-0001",
            "NORTE-F05-13", 35000, "GTQ", "idem-fixture-0002", "2026-12-13T18:05:00.000Z", "TARJETA");

    private static final Path FIXTURES =
            Path.of(System.getProperty("ticketera.esquemas.dir", "../schemas")).resolve("fixtures");

    private FixturesOrden() {
    }

    // Cuerpo Avro versionado en el repositorio, sin los 5 bytes de cabecera del formato en el cable
    static byte[] cuerpo(String nombre) throws IOException {
        return Files.readAllBytes(FIXTURES.resolve(nombre));
    }

    static byte[] binario(GenericRecord registro) throws IOException {
        ByteArrayOutputStream salida = new ByteArrayOutputStream();
        BinaryEncoder codificador = EncoderFactory.get().binaryEncoder(salida, null);
        new GenericDatumWriter<GenericRecord>(registro.getSchema()).write(registro, codificador);
        codificador.flush();
        return salida.toByteArray();
    }
}
