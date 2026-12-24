package ticketera.ordenes.kafka;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;

import org.apache.avro.Schema;
import org.apache.avro.generic.GenericData;
import org.apache.avro.generic.GenericRecord;

import ticketera.ordenes.dominio.OrdenCreada;

/** OrdenCreadaAvro convierte OrdenCreada en un registro Avro genérico con el esquema v1 o v2 de practica6/schemas */
public final class OrdenCreadaAvro {

    /** V1 es OrdenCreada-v1.avsc, el que registra scripts/desplegar-servicios.sh */
    private static final Schema V1 = cargar("/esquemas/OrdenCreada-v1.avsc");

    /** V2 es OrdenCreada-v2.avsc, con metodoPago opcional */
    private static final Schema V2 = cargar("/esquemas/OrdenCreada-v2.avsc");

    /** OrdenCreadaAvro es privado porque la clase solo tiene métodos estáticos */
    private OrdenCreadaAvro() {
    }

    /** esquema devuelve la versión pedida o rechaza una versión desconocida */
    public static Schema esquema(int version) {
        return switch (version) {
            case 1 -> V1;
            case 2 -> V2;
            default -> throw new IllegalArgumentException("La versión de OrdenCreada debe ser 1 o 2, no " + version);
        };
    }

    /** aRegistro llena el registro; con v1 el método de pago no existe y se descarta */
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

    /** cargar lee un esquema del classpath con un parser nuevo, porque v1 y v2 tienen el mismo nombre completo */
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
