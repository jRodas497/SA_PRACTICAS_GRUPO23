package ticketera.plataforma.fallas;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Duration;
import org.junit.jupiter.api.Test;

/** PropiedadesDeFallasTest comprueba los valores seguros y los rangos de las fallas controladas */
class PropiedadesDeFallasTest {

    /** sinValoresNoHayFallas verifica que una latencia ausente es cero y que eso no activa nada */
    @Test
    void sinValoresNoHayFallas() {
        PropiedadesDeFallas propiedades = new PropiedadesDeFallas(null, 0);

        assertThat(propiedades.latencia()).isZero();
        assertThat(new FallasControladas(propiedades).activas()).isFalse();
        assertThat(new FallasControladas(PropiedadesDeFallas.sinFallas()).activas()).isFalse();
    }

    /** cualquieraDeLasDosLasActiva verifica latencia sola y errores solos */
    @Test
    void cualquieraDeLasDosLasActiva() {
        assertThat(new FallasControladas(new PropiedadesDeFallas(Duration.ofMillis(1), 0)).activas()).isTrue();
        assertThat(new FallasControladas(new PropiedadesDeFallas(Duration.ZERO, 0.01)).activas()).isTrue();
    }

    /** losValoresFueraDeRangoDetienenElArranque verifica el mensaje con el nombre de la variable */
    @Test
    void losValoresFueraDeRangoDetienenElArranque() {
        assertThatThrownBy(() -> new PropiedadesDeFallas(Duration.ofSeconds(-1), 0))
                .hasMessageContaining("FALLA_LATENCIA");
        assertThatThrownBy(() -> new PropiedadesDeFallas(Duration.ZERO, 1.5))
                .hasMessageContaining("FALLA_TASA_ERRORES");
        assertThatThrownBy(() -> new PropiedadesDeFallas(Duration.ZERO, -0.1))
                .hasMessageContaining("FALLA_TASA_ERRORES");
        assertThatThrownBy(() -> new PropiedadesDeFallas(Duration.ZERO, Double.NaN))
                .hasMessageContaining("FALLA_TASA_ERRORES");
    }
}
