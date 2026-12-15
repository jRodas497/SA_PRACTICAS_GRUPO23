package ticketera.ordenes.dominio;

import static org.assertj.core.api.Assertions.assertThat;

import java.time.Instant;

import org.junit.jupiter.api.Test;

// El evento se arma solo a partir de la solicitud y la hora: misma clave, mismo ordenId
class OrdenCreadaTest {

    private static final SolicitudOrden SOLICITUD =
            new SolicitudOrden("EVT-ESTADIO-0001", "NORTE-F05-12", 35000, "GTQ", "idem-fixture-0001", null);

    @Test
    void ordenIdEsElUuidV3DeLaClaveComoEnLosFixtures() {
        assertThat(OrdenCreada.ordenIdPara("idem-fixture-0001")).isEqualTo("32b724c4-6d8c-34c2-9956-92d58b8418ff");
        assertThat(OrdenCreada.ordenIdPara("idem-fixture-0002")).isEqualTo("9653e098-6060-32fc-ba6d-9e06276ecedc");
    }

    @Test
    void copiaLosDatosDeLaSolicitudYDerivaElOrdenId() {
        OrdenCreada evento = OrdenCreada.desde(SOLICITUD, Instant.parse("2026-12-13T18:00:00Z"));

        assertThat(evento.ordenId()).isEqualTo("32b724c4-6d8c-34c2-9956-92d58b8418ff");
        assertThat(evento.eventoId()).isEqualTo("EVT-ESTADIO-0001");
        assertThat(evento.asiento()).isEqualTo("NORTE-F05-12");
        assertThat(evento.monto()).isEqualTo(35000);
        assertThat(evento.moneda()).isEqualTo("GTQ");
        assertThat(evento.idempotencyKey()).isEqualTo("idem-fixture-0001");
        assertThat(evento.metodoPago()).isNull();
    }

    // Instant.toString() omite los milisegundos cuando son cero; el contrato exige siempre tres dígitos
    @Test
    void fechaSiempreLlevaMilisegundosEnUtc() {
        assertThat(OrdenCreada.desde(SOLICITUD, Instant.parse("2026-12-13T18:00:00Z")).fecha())
                .isEqualTo("2026-12-13T18:00:00.000Z");
        assertThat(OrdenCreada.desde(SOLICITUD, Instant.parse("2026-12-13T18:00:00.123456789Z")).fecha())
                .isEqualTo("2026-12-13T18:00:00.123Z");
    }

    @Test
    void mismaClaveEnOtraHoraDaElMismoOrdenIdPeroOtraFecha() {
        OrdenCreada primera = OrdenCreada.desde(SOLICITUD, Instant.parse("2026-12-13T18:00:00Z"));
        OrdenCreada reintento = OrdenCreada.desde(SOLICITUD, Instant.parse("2026-12-13T18:00:05Z"));

        assertThat(reintento.ordenId()).isEqualTo(primera.ordenId());
        assertThat(reintento.fecha()).isNotEqualTo(primera.fecha());
    }

    @Test
    void conservaElMetodoPagoCuandoVieneEnLaSolicitud() {
        SolicitudOrden conMetodo =
                new SolicitudOrden("EVT-ESTADIO-0001", "NORTE-F05-13", 35000, "GTQ", "idem-fixture-0002", "TARJETA");
        assertThat(OrdenCreada.desde(conMetodo, Instant.EPOCH).metodoPago()).isEqualTo("TARJETA");
    }
}
