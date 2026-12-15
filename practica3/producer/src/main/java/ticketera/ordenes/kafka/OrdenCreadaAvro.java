package ticketera.ordenes.kafka;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;

import org.apache.avro.Schema;
import org.apache.avro.generic.GenericData;
import org.apache.avro.generic.GenericRecord;

import ticketera.ordenes.dominio.OrdenCreada;

// Convierte OrdenCreada en un registro Avro genérico con el esquema v1 o v2 de schemas/, que Maven copia al
// classpath. No hay clases generadas: el esquema del repositorio es la única fuente
public final class OrdenCreadaAvro {

    private static final Schema V1 = cargar("/esquemas/OrdenCreada-v1.avsc");
    private static final Schema V2 = cargar("/esquemas/OrdenCreada-v2.avsc");

    private OrdenCreadaAvro() {
    }

    public static Schema esquema(int version) {
        return switch (version) {
            case 1 -> V1;
            case 2 -> V2;
            default -> throw new IllegalArgumentException(
                    "La versión de OrdenCreada debe ser 1 o 2, no " + version);
        };
    }

    // Con v1 el método de pago no existe en el esquema y se descarta; con v2 queda null si no vino
    public static GenericRecord aRegistro(OrdenCreada e, int version) {
        Schema esquema = esquema(version);
        GenericRecord registro = new GenericData.Record(esquema);
        registro.put("ordenId", e.ordenId());
        registro.put("eventoId", e.eventoId());
        registro.put("asiento", e.asiento());
        registro.put("monto", e.monto());
        registro.put("moneda", e.moneda());
        registro.put("idempotencyKey", e.idempotencyKey());
        registro.put("fecha", e.fecha());
        if (esquema.getField("metodoPago") != null) {
            registro.put("metodoPago", e.metodoPago());
        }
        return registro;
    }

    // Cada esquema con un parser nuevo: un mismo parser no admite dos tipos con el mismo nombre completo
    private static Schema cargar(String recurso) {
        try (InputStream entrada = OrdenCreadaAvro.class.getResourceAsStream(recurso)) {
            if (entrada == null) {
                throw new IllegalStateException("No está en el classpath: " + recurso);
            }
            return new Schema.Parser().parse(entrada);
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
    }
}
