package ticketera.ordenes.duplicados;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.function.Supplier;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

// Opciones de la herramienta: --veces, --idempotency-key y --version, con los valores por defecto acordados
class OpcionesDuplicadosTest {

    private static final Supplier<String> CLAVE_NUEVA = () -> "dup-generada-0001";

    @Test
    void sinArgumentosSon100EnviosConClaveNuevaYLaVersionDelEntorno() {
        assertThat(OpcionesDuplicados.leer(new String[0], "2", CLAVE_NUEVA))
                .isEqualTo(new OpcionesDuplicados(100, "dup-generada-0001", 2));
    }

    @Test
    void sinVersionEnElEntornoEscribeV1() {
        assertThat(OpcionesDuplicados.leer(new String[0], null, CLAVE_NUEVA).version()).isEqualTo(1);
    }

    @Test
    void leeLasTresOpcionesYLaVersionDeLaLineaGanaALaDelEntorno() {
        String[] args = {"--veces", "5", "--idempotency-key", "idem-prueba-0001", "--version", "2"};

        assertThat(OpcionesDuplicados.leer(args, "1", CLAVE_NUEVA))
                .isEqualTo(new OpcionesDuplicados(5, "idem-prueba-0001", 2));
    }

    // Repetir la prueba con la misma clave debe dar el mismo ordenId: la clave dada no se reemplaza
    @Test
    void conClaveIndicadaNoGeneraOtra() {
        Supplier<String> prohibido = () -> {
            throw new AssertionError("no debía generar una clave");
        };

        String[] args = {"--idempotency-key", "idem-prueba-0001"};

        assertThat(OpcionesDuplicados.leer(args, "1", prohibido).idempotencyKey()).isEqualTo("idem-prueba-0001");
    }

    @ParameterizedTest
    @CsvSource(delimiter = '|', value = {
            "--veces 0         | --veces: debe ser un entero de 1 a 1000",
            "--veces 1001      | --veces: debe ser un entero de 1 a 1000",
            "--veces cien      | --veces: debe ser un entero de 1 a 1000",
            "--version 3       | --version: debe ser 1 o 2",
            "--repetir 5       | opción desconocida: --repetir",
            "--veces           | --veces: falta el valor",
            "--idempotency-key | --idempotency-key: falta el valor"})
    void rechazaOpcionesInvalidas(String linea, String mensaje) {
        assertThatThrownBy(() -> OpcionesDuplicados.leer(linea.split(" "), "1", CLAVE_NUEVA))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage(mensaje);
    }

    @Test
    void rechazaUnaVersionInvalidaEnElEntorno() {
        assertThatThrownBy(() -> OpcionesDuplicados.leer(new String[0], "3", CLAVE_NUEVA))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("ORDEN_ESQUEMA_VERSION: debe ser 1 o 2");
    }
}
