package ticketera.ordenes.duplicados;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;

// La salida es una sola línea JSON con los campos acordados con el integrante 3 para test-duplicates.sh
class ResultadoDuplicadosTest {

    private static final String ORDEN_ID = "32b724c4-6d8c-34c2-9956-92d58b8418ff";

    @Test
    void exitoImprimeLosCamposAcordadosSinError() {
        ResultadoDuplicados r =
                new ResultadoDuplicados(ORDEN_ID, "idem-fixture-0001", 100, 100, 1, 40L, 139L, null);

        assertThat(r.exitoso()).isTrue();
        assertThat(r.json()).isEqualTo("{\"ordenId\":\"" + ORDEN_ID + "\",\"idempotencyKey\":\"idem-fixture-0001\","
                + "\"enviados\":100,\"confirmados\":100,\"particion\":1,\"offsetInicial\":40,\"offsetFinal\":139}");
    }

    @Test
    void fallaSinConfirmacionesDejaPosicionesEnNullYAgregaElError() {
        ResultadoDuplicados r = new ResultadoDuplicados(ORDEN_ID, "idem-fixture-0001", 1, 0, null, null, null,
                "Kafka no confirmó la orden en 10000 ms");

        assertThat(r.exitoso()).isFalse();
        assertThat(r.json()).endsWith("\"enviados\":1,\"confirmados\":0,\"particion\":null,\"offsetInicial\":null,"
                + "\"offsetFinal\":null,\"error\":\"Kafka no confirmó la orden en 10000 ms\"}");
    }

    // El texto del error viene de excepciones: comillas, barras y saltos de línea no deben romper el JSON
    @Test
    void escapaElTextoDelError() {
        ResultadoDuplicados r = new ResultadoDuplicados(ORDEN_ID, "idem-fixture-0001", 3, 2, 0, 7L, 8L,
                "dijo \"no\"\nen C:\\kafka\t" + (char) 1);

        assertThat(r.json()).endsWith("\"error\":\"dijo \\\"no\\\"\\nen C:\\\\kafka\\t\\u0001\"}");
    }
}
