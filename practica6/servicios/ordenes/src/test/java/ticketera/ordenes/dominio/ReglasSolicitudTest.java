package ticketera.ordenes.dominio;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;

/** ReglasSolicitudTest comprueba que el asiento acepta los UUID de Inventario y que las demás reglas siguen igual */
class ReglasSolicitudTest {

    /** UUID_ASIENTO es un asiento_id real de servicios/inventario/fixtures/asientos.csv */
    private static final String UUID_ASIENTO = "b681796d-f802-6bbd-6bd6-e80c50db6ed7";

    /** UUID_EVENTO es el evento de ese asiento */
    private static final String UUID_EVENTO = "28034012-fc1d-45dd-b034-1b324758f0dc";

    /** con arma una solicitud válida con el asiento indicado */
    private static SolicitudOrden con(String asiento) {
        return new SolicitudOrden(UUID_EVENTO, asiento, 35000, "GTQ", "k6-prueba-0001", null);
    }

    /** aceptaElAsientoIdDeInventario usa un UUID en minúsculas de 36 caracteres */
    @Test
    void aceptaElAsientoIdDeInventario() {
        assertThat(ReglasSolicitud.errores(con(UUID_ASIENTO))).isEmpty();
    }

    /** aceptaElFormatoDeLaPractica3 mantiene los códigos como NORTE-F05-12 */
    @Test
    void aceptaElFormatoDeLaPractica3() {
        assertThat(ReglasSolicitud.errores(con("NORTE-F05-12"))).isEmpty();
    }

    /** rechazaAsientoVacioOLargoOConEspacios deja el resto de casos como inválidos */
    @Test
    void rechazaAsientoVacioOLargoOConEspacios() {
        assertThat(ReglasSolicitud.errores(con(""))).singleElement().asString().startsWith("asiento:");
        assertThat(ReglasSolicitud.errores(con("a".repeat(65)))).singleElement().asString().startsWith("asiento:");
        assertThat(ReglasSolicitud.errores(con("NORTE F05"))).singleElement().asString().startsWith("asiento:");
    }

    /** listaTodosLosCamposInvalidos devuelve un error por campo */
    @Test
    void listaTodosLosCamposInvalidos() {
        SolicitudOrden mala = new SolicitudOrden("", "", 0, "gtq", "corta", "tarjeta");
        assertThat(ReglasSolicitud.errores(mala)).hasSize(6);
    }
}
