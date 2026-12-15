package ticketera.ordenes.duplicados;

import java.io.PrintStream;
import java.time.Clock;
import java.time.Duration;
import java.util.Arrays;
import java.util.Map;
import java.util.UUID;
import java.util.function.Function;

import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.Producer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.springframework.boot.convert.DurationStyle;

import ticketera.ordenes.aplicacion.SolicitudInvalidaException;
import ticketera.ordenes.kafka.ConfiguracionProductor;
import ticketera.ordenes.kafka.PublicadorKafka;

// Herramienta de 100 duplicados: publica el mismo OrdenCreada N veces directo en Kafka, sin el servidor gRPC.
// Usa las mismas variables de entorno, la misma configuración idempotente y el mismo adaptador que el productor.
// stdout lleva solo la línea JSON; el resto va a stderr. Sale con 0 si se confirmaron todos, 1 si falló la
// publicación y 2 si la configuración o las opciones son inválidas
public final class HerramientaDuplicados {

    static final String USO = "Uso: publish-duplicates [--veces N] [--idempotency-key CLAVE] [--version 1|2]";

    private HerramientaDuplicados() {
    }

    public static void main(String[] args) {
        // Sin esto, Logback escribe en DEBUG por stdout y la línea JSON queda enterrada en el log de Kafka
        if (System.getProperty("logback.configurationFile") == null) {
            System.setProperty("logback.configurationFile", "logback-duplicados.xml");
        }
        System.exit(ejecutar(args, System.getenv(), KafkaProducer::new, Clock.systemUTC(), System.out, System.err));
    }

    static int ejecutar(String[] args, Map<String, String> entorno,
            Function<Map<String, Object>, Producer<String, Object>> fabrica, Clock reloj, PrintStream salida,
            PrintStream errores) {
        if (Arrays.asList(args).contains("--ayuda") || Arrays.asList(args).contains("-h")) {
            salida.println(USO);
            return 0;
        }
        try {
            String bootstrap = requerida(entorno, "KAFKA_BOOTSTRAP_SERVERS");
            String registry = requerida(entorno, "SCHEMA_REGISTRY_URL");
            String topico = entorno.getOrDefault("TOPICO_ORDENES_CREADAS", "ordenes.creadas");
            Duration espera = DurationStyle.detectAndParse(entorno.getOrDefault("ESPERA_CONFIRMACION", "10s"));
            OpcionesDuplicados o = OpcionesDuplicados.leer(args, entorno.get("ORDEN_ESQUEMA_VERSION"),
                    () -> "dup-" + UUID.randomUUID());

            Map<String, Object> propiedades = ConfiguracionProductor.propiedades(bootstrap, registry, espera);
            propiedades.put(ProducerConfig.CLIENT_ID_CONFIG, "publicador-duplicados");
            errores.printf("Publicando %d veces OrdenCreada v%d con idempotency_key %s en %s (bootstrap %s)%n",
                    o.veces(), o.version(), o.idempotencyKey(), topico, bootstrap);

            try (Producer<String, Object> productor = fabrica.apply(propiedades)) {
                PublicadorKafka publicador = new PublicadorKafka(productor, topico, o.version(), espera);
                ResultadoDuplicados r = PublicacionRepetida.ejecutar(publicador, reloj, o);
                salida.println(r.json());
                if (!r.exitoso()) {
                    errores.printf("Se detuvo en el envío %d de %d con %d confirmados: %s%n", r.enviados(),
                            o.veces(), r.confirmados(), r.error());
                    return 1;
                }
                errores.printf("%d de %d confirmados en la partición %d, offsets %d a %d%n", r.confirmados(),
                        o.veces(), r.particion(), r.offsetInicial(), r.offsetFinal());
                return 0;
            }
        } catch (IllegalArgumentException | SolicitudInvalidaException e) {
            errores.println(e.getMessage());
            errores.println(USO);
            return 2;
        }
    }

    private static String requerida(Map<String, String> entorno, String variable) {
        String valor = entorno.get(variable);
        if (valor == null || valor.isBlank()) {
            throw new IllegalArgumentException("Falta la variable " + variable);
        }
        return valor;
    }
}
