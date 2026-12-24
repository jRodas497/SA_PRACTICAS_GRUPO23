package ticketera.ordenes.kafka;

import java.nio.charset.StandardCharsets;

import org.apache.kafka.common.header.Headers;

import io.opentelemetry.context.propagation.TextMapSetter;

/** CabecerasKafka escribe el contexto W3C en los headers del mensaje, reemplazando un valor anterior */
public final class CabecerasKafka implements TextMapSetter<Headers> {

    /** ESCRITOR es la instancia que usa el propagador de OpenTelemetry */
    public static final CabecerasKafka ESCRITOR = new CabecerasKafka();

    /** CabecerasKafka es privado porque basta con una instancia */
    private CabecerasKafka() {
    }

    /** set deja un solo header con esa clave */
    @Override
    public void set(Headers cabeceras, String clave, String valor) {
        if (cabeceras == null) {
            return;
        }
        cabeceras.remove(clave);
        cabeceras.add(clave, valor.getBytes(StandardCharsets.UTF_8));
    }
}
