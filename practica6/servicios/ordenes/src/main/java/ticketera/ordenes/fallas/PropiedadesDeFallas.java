package ticketera.ordenes.fallas;

import java.time.Duration;

import org.springframework.boot.context.properties.ConfigurationProperties;

/** PropiedadesDeFallas son FALLA_LATENCIA y FALLA_TASA_ERRORES; un valor fuera de rango detiene el arranque */
@ConfigurationProperties("ticketera.fallas")
public record PropiedadesDeFallas(Duration latencia, double tasaErrores) {

    /** PropiedadesDeFallas toma la latencia ausente como cero y rechaza negativos y tasas fuera de 0 a 1 */
    public PropiedadesDeFallas {
        latencia = latencia == null ? Duration.ZERO : latencia;
        if (latencia.isNegative()) {
            throw new IllegalArgumentException(FallasControladas.VARIABLE_LATENCIA + " no puede ser negativa: " + latencia);
        }
        if (!(tasaErrores >= 0 && tasaErrores <= 1)) {
            throw new IllegalArgumentException(
                    FallasControladas.VARIABLE_ERRORES + " debe estar entre 0 y 1: " + tasaErrores);
        }
    }

    /** sinFallas son los valores por defecto, que no agregan nada */
    public static PropiedadesDeFallas sinFallas() {
        return new PropiedadesDeFallas(Duration.ZERO, 0);
    }
}
