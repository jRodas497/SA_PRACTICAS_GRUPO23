package ticketera.ordenes.dominio;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

// Reglas de docs/contratos.md: cada campo inválido produce un mensaje "campo: regla"
class ReglasSolicitudTest {

    private static SolicitudOrden valida() {
        return new SolicitudOrden("EVT-ESTADIO-0001", "NORTE-F05-12", 35000, "GTQ", "idem-fixture-0001", null);
    }

    @Test
    void solicitudValidaNoTieneErrores() {
        assertThat(ReglasSolicitud.errores(valida())).isEmpty();
    }

    @Test
    void metodoPagoValidoNoTieneErrores() {
        SolicitudOrden s = new SolicitudOrden("EVT-1", "A-1", 1, "USD", "12345678", "TARJETA");
        assertThat(ReglasSolicitud.errores(s)).isEmpty();
    }

    @ParameterizedTest(name = "evento_id=''{0}''")
    @CsvSource(value = {"''", "EVT 0001", "EVT.0001", "' EVT-1'"}, quoteCharacter = '\'')
    void eventoIdInvalido(String eventoId) {
        SolicitudOrden s = new SolicitudOrden(eventoId, "NORTE-F05-12", 35000, "GTQ", "idem-fixture-0001", null);
        assertThat(ReglasSolicitud.errores(s))
                .containsExactly("evento_id: debe tener de 1 a 64 caracteres A-Z, a-z, 0-9, - o _");
    }

    @Test
    void eventoIdDe65CaracteresEsInvalidoY64Valido() {
        SolicitudOrden largo = new SolicitudOrden("E".repeat(65), "A-1", 1, "GTQ", "12345678", null);
        SolicitudOrden justo = new SolicitudOrden("E".repeat(64), "A-1", 1, "GTQ", "12345678", null);
        assertThat(ReglasSolicitud.errores(largo)).hasSize(1);
        assertThat(ReglasSolicitud.errores(justo)).isEmpty();
    }

    @ParameterizedTest(name = "asiento=''{0}''")
    @CsvSource(value = {"''", "norte-f05-12", "NORTE_F05", "NORTE F05", "A23456789012345678901234567890123"},
            quoteCharacter = '\'')
    void asientoInvalido(String asiento) {
        SolicitudOrden s = new SolicitudOrden("EVT-1", asiento, 35000, "GTQ", "idem-fixture-0001", null);
        assertThat(ReglasSolicitud.errores(s)).containsExactly("asiento: debe tener de 1 a 32 caracteres A-Z, 0-9 o -");
    }

    @ParameterizedTest(name = "monto={0}")
    @CsvSource({"0", "-1", "-35000"})
    void montoNoPositivo(long monto) {
        SolicitudOrden s = new SolicitudOrden("EVT-1", "A-1", monto, "GTQ", "idem-fixture-0001", null);
        assertThat(ReglasSolicitud.errores(s)).containsExactly("monto: debe ser mayor que 0");
    }

    @ParameterizedTest(name = "moneda=''{0}''")
    @CsvSource(value = {"''", "gtq", "GT", "GTQQ", "' GTQ'"}, quoteCharacter = '\'')
    void monedaInvalida(String moneda) {
        SolicitudOrden s = new SolicitudOrden("EVT-1", "A-1", 1, moneda, "idem-fixture-0001", null);
        assertThat(ReglasSolicitud.errores(s)).containsExactly("moneda: debe tener 3 letras mayúsculas");
    }

    @ParameterizedTest(name = "idempotency_key=''{0}''")
    @CsvSource(value = {"''", "1234567", "clave con espacios", "clave.con.puntos"}, quoteCharacter = '\'')
    void claveInvalida(String clave) {
        SolicitudOrden s = new SolicitudOrden("EVT-1", "A-1", 1, "GTQ", clave, null);
        assertThat(ReglasSolicitud.errores(s))
                .containsExactly("idempotency_key: debe tener de 8 a 128 caracteres A-Z, a-z, 0-9, - o _");
    }

    @Test
    void claveDe129CaracteresEsInvalidaY128Valida() {
        assertThat(ReglasSolicitud.errores(new SolicitudOrden("E", "A", 1, "GTQ", "k".repeat(129), null))).hasSize(1);
        assertThat(ReglasSolicitud.errores(new SolicitudOrden("E", "A", 1, "GTQ", "k".repeat(128), null))).isEmpty();
    }

    // Si metodo_pago viene, aunque sea vacío, debe cumplir su regla; si no viene (null) no se valida
    @ParameterizedTest(name = "metodo_pago=''{0}''")
    @CsvSource(value = {"''", "tarjeta", "TARJETA-1", "TARJETA DEBITO"}, quoteCharacter = '\'')
    void metodoPagoInvalido(String metodoPago) {
        SolicitudOrden s = new SolicitudOrden("EVT-1", "A-1", 1, "GTQ", "idem-fixture-0001", metodoPago);
        assertThat(ReglasSolicitud.errores(s)).containsExactly("metodo_pago: debe tener de 1 a 32 caracteres A-Z o _");
    }

    @Test
    void variosCamposInvalidosSeReportanJuntosEnElOrdenDelContrato() {
        SolicitudOrden s = new SolicitudOrden("", "A-1", 0, "gtq", "idem-fixture-0001", null);
        assertThat(ReglasSolicitud.errores(s)).containsExactly(
                "evento_id: debe tener de 1 a 64 caracteres A-Z, a-z, 0-9, - o _",
                "monto: debe ser mayor que 0",
                "moneda: debe tener 3 letras mayúsculas");
    }
}
