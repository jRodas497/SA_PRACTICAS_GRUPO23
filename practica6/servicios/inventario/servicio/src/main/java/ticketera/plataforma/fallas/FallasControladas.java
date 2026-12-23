package ticketera.plataforma.fallas;

import com.google.rpc.Code;
import io.opentelemetry.api.common.AttributeKey;
import io.opentelemetry.api.common.Attributes;
import io.opentelemetry.api.trace.Span;
import java.time.Duration;
import java.util.concurrent.ThreadLocalRandom;
import java.util.function.DoubleSupplier;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import ticketera.plataforma.grpc.ErroresGrpc;

/**
 * FallasControladas agrega, por configuración, latencia o errores a una operación para las demostraciones de
 * observabilidad. Cada falla aplicada queda en un log WARN y en un evento del span activo, con el nombre de la variable
 * que la activa, para que la traza y sus logs expliquen la causa. Con los valores por defecto no hace nada.
 */
public class FallasControladas {

    /** RAZON es el reason del ErrorInfo de un error provocado por esta clase */
    public static final String RAZON = "FALLA_CONTROLADA";

    /** VARIABLE_LATENCIA es la variable de entorno que fija la latencia */
    public static final String VARIABLE_LATENCIA = "FALLA_LATENCIA";

    /** VARIABLE_ERRORES es la variable de entorno que fija la fracción de operaciones que fallan */
    public static final String VARIABLE_ERRORES = "FALLA_TASA_ERRORES";

    private static final Logger LOG = LoggerFactory.getLogger(FallasControladas.class);

    private static final AttributeKey<Long> LATENCIA_MS = AttributeKey.longKey("ticketera.falla.latencia_ms");

    private static final AttributeKey<String> VARIABLE = AttributeKey.stringKey("ticketera.falla.variable");

    private final Duration latencia;
    private final double tasaErrores;
    private final DoubleSupplier azar;
    private final Espera espera;

    /** Espera detiene el hilo; las pruebas la reemplazan para no dormir de verdad */
    @FunctionalInterface
    public interface Espera {
        void esperar(Duration duracion) throws InterruptedException;
    }

    /** FallasControladas usa el azar y la espera reales */
    public FallasControladas(PropiedadesDeFallas propiedades) {
        this(propiedades, () -> ThreadLocalRandom.current().nextDouble(), Thread::sleep);
    }

    /** FallasControladas recibe el azar, entre 0 y 1, y la forma de esperar */
    public FallasControladas(PropiedadesDeFallas propiedades, DoubleSupplier azar, Espera espera) {
        this.latencia = propiedades.latencia();
        this.tasaErrores = propiedades.tasaErrores();
        this.azar = azar;
        this.espera = espera;
    }

    /** activas indica si hay alguna falla configurada */
    public boolean activas() {
        return !latencia.isZero() || tasaErrores > 0;
    }

    /**
     * aplicar espera la latencia configurada y después, con la probabilidad configurada, lanza un INTERNAL con la razón
     * FALLA_CONTROLADA. Se llama dentro del span de la operación, para que la espera y el error queden en él.
     */
    public void aplicar(String operacion) {
        if (!latencia.isZero()) {
            LOG.atWarn().addKeyValue("modulo", "inventario").addKeyValue("operacion", operacion)
                    .addKeyValue("falla", "latencia").addKeyValue("latenciaMs", latencia.toMillis())
                    .log("Latencia controlada de {} ms antes de {} ({}={})", latencia.toMillis(), operacion,
                            VARIABLE_LATENCIA, latencia);
            Span.current().addEvent("falla.latencia", Attributes.of(
                    LATENCIA_MS, latencia.toMillis(), VARIABLE, VARIABLE_LATENCIA));
            esperar();
        }
        if (tasaErrores > 0 && azar.getAsDouble() < tasaErrores) {
            LOG.atWarn().addKeyValue("modulo", "inventario").addKeyValue("operacion", operacion)
                    .addKeyValue("falla", "error")
                    .log("Error controlado en {} ({}={})", operacion, VARIABLE_ERRORES, tasaErrores);
            Span.current().addEvent("falla.error", Attributes.of(VARIABLE, VARIABLE_ERRORES));
            throw ErroresGrpc.crear(Code.INTERNAL, RAZON, "Ocurrió un error interno");
        }
    }

    /** esperar duerme la latencia; si interrumpen el hilo, conserva la marca y sigue sin esperar el resto */
    private void esperar() {
        try {
            espera.esperar(latencia);
        } catch (InterruptedException interrumpida) {
            Thread.currentThread().interrupt();
        }
    }
}
