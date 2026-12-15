package ticketera.ordenes.aplicacion;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;

import org.junit.jupiter.api.Test;

import ticketera.ordenes.aplicacion.CrearOrden.OrdenRegistrada;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.dominio.SolicitudOrden;

// CrearOrden valida, arma el evento y solo responde si el publicador confirmó la escritura
class CrearOrdenTest {

    private static final Clock RELOJ = Clock.fixed(Instant.parse("2026-12-13T18:00:00Z"), ZoneOffset.UTC);

    private final PublicadorFalso publicador = new PublicadorFalso();
    private final CrearOrden crearOrden = new CrearOrden(publicador, RELOJ);

    private static SolicitudOrden valida() {
        return new SolicitudOrden("EVT-ESTADIO-0001", "NORTE-F05-12", 35000, "GTQ", "idem-fixture-0001", null);
    }

    @Test
    void solicitudValidaPublicaUnEventoYDevuelveDondeQuedoEscrito() {
        OrdenRegistrada registrada = crearOrden.ejecutar(valida());

        assertThat(publicador.publicados).hasSize(1);
        assertThat(publicador.publicados.getFirst().ordenId()).isEqualTo("32b724c4-6d8c-34c2-9956-92d58b8418ff");
        assertThat(publicador.publicados.getFirst().fecha()).isEqualTo("2026-12-13T18:00:00.000Z");
        assertThat(registrada.evento()).isEqualTo(publicador.publicados.getFirst());
        assertThat(registrada.publicacion())
                .isEqualTo(new PublicadorOrdenes.Publicacion("ordenes.creadas", 1, 0, 1));
    }

    @Test
    void solicitudInvalidaNoPublicaNadaYListaLosErrores() {
        SolicitudOrden invalida = new SolicitudOrden("EVT-1", "A-1", 0, "gtq", "idem-fixture-0001", null);

        assertThatThrownBy(() -> crearOrden.ejecutar(invalida))
                .isInstanceOf(SolicitudInvalidaException.class)
                .hasMessage("monto: debe ser mayor que 0; moneda: debe tener 3 letras mayúsculas");
        assertThat(publicador.publicados).isEmpty();
    }

    // Sin confirmación no hay respuesta de éxito: el error del publicador sale tal cual hacia gRPC
    @Test
    void siElPublicadorNoConfirmaElErrorSePropaga() {
        PublicacionFallidaException sinAck =
                new PublicacionFallidaException(Motivo.SIN_CONFIRMACION, "Kafka no confirmó", null);
        publicador.fallarCon(sinAck);

        assertThatThrownBy(() -> crearOrden.ejecutar(valida())).isSameAs(sinAck);
    }

    @Test
    void reintentoConLaMismaClavePublicaElMismoOrdenId() {
        crearOrden.ejecutar(valida());
        crearOrden.ejecutar(valida());

        assertThat(publicador.publicados).extracting("ordenId").containsOnly("32b724c4-6d8c-34c2-9956-92d58b8418ff");
    }
}
