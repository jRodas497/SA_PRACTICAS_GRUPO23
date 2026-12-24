package ticketera.ordenes.aplicacion;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.Test;

import io.grpc.Metadata;
import io.grpc.Status;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.dominio.OrdenCreada;
import ticketera.ordenes.dominio.SolicitudOrden;

/** CrearOrdenTest prueba el orden reservar y después publicar, con Inventario y Kafka falsos */
class CrearOrdenTest {

    /** RELOJ fija la fecha del evento */
    private static final Clock RELOJ = Clock.fixed(Instant.parse("2026-12-23T18:00:00Z"), ZoneOffset.UTC);

    /** SOLICITUD es una compra válida con ids de Inventario */
    private static final SolicitudOrden SOLICITUD = new SolicitudOrden("28034012-fc1d-45dd-b034-1b324758f0dc",
            "b681796d-f802-6bbd-6bd6-e80c50db6ed7", 35000, "GTQ", "k6-prueba-0001", null);

    private final ReservasFalsas reservas = new ReservasFalsas();
    private final PublicadorFalso publicador = new PublicadorFalso();
    private final CrearOrden crearOrden = new CrearOrden(reservas, publicador, RELOJ);

    /** reservaConLaClaveComoRequestIdYDespuesPublica comprueba el flujo feliz */
    @Test
    void reservaConLaClaveComoRequestIdYDespuesPublica() {
        OrdenRegistrada registrada = crearOrden.ejecutar(SOLICITUD, "ana");

        assertThat(reservas.pedidas).containsExactly("ana|k6-prueba-0001|b681796d-f802-6bbd-6bd6-e80c50db6ed7");
        assertThat(publicador.publicados).singleElement().satisfies(evento -> {
            assertThat(evento.ordenId()).isEqualTo(OrdenCreada.ordenIdPara("k6-prueba-0001"));
            assertThat(evento.asiento()).isEqualTo(SOLICITUD.asiento());
            assertThat(evento.fecha()).isEqualTo("2026-12-23T18:00:00.000Z");
        });
        assertThat(registrada.reserva().reservaId()).isEqualTo("reserva-1");
    }

    /** asientoOcupadoNoPublica deja pasar el estado de Inventario sin escribir en Kafka */
    @Test
    void asientoOcupadoNoPublica() {
        reservas.rechazo = Status.FAILED_PRECONDITION.withDescription("el asiento no está disponible");

        assertThatThrownBy(() -> crearOrden.ejecutar(SOLICITUD, "ana"))
                .isInstanceOfSatisfying(ReservaFallidaException.class,
                        e -> assertThat(e.estado().getCode()).isEqualTo(Status.Code.FAILED_PRECONDITION));
        assertThat(publicador.publicados).isEmpty();
    }

    /** solicitudInvalidaNoLlamaAInventario valida antes de reservar */
    @Test
    void solicitudInvalidaNoLlamaAInventario() {
        SolicitudOrden mala = new SolicitudOrden("", SOLICITUD.asiento(), 35000, "GTQ", "k6-prueba-0001", null);

        assertThatThrownBy(() -> crearOrden.ejecutar(mala, "ana")).isInstanceOf(SolicitudInvalidaException.class);
        assertThat(reservas.pedidas).isEmpty();
        assertThat(publicador.publicados).isEmpty();
    }

    /** reintentoTrasFalloDeKafkaReutilizaLaReserva pide otra vez con la misma clave y recibe la misma reserva */
    @Test
    void reintentoTrasFalloDeKafkaReutilizaLaReserva() {
        publicador.falla = new PublicacionFallidaException(Motivo.SIN_CONFIRMACION, "broker caído", null);
        assertThatThrownBy(() -> crearOrden.ejecutar(SOLICITUD, "ana"))
                .isInstanceOf(PublicacionFallidaException.class);

        publicador.falla = null;
        OrdenRegistrada registrada = crearOrden.ejecutar(SOLICITUD, "ana");

        assertThat(reservas.pedidas).hasSize(2).containsOnly(
                "ana|k6-prueba-0001|b681796d-f802-6bbd-6bd6-e80c50db6ed7");
        assertThat(registrada.reserva().reservaId()).isEqualTo("reserva-1");
        assertThat(publicador.publicados).hasSize(1);
    }

    /** ReservasFalsas responde la misma reserva para el mismo comprador y request_id */
    private static final class ReservasFalsas implements ReservasDeInventario {

        private final List<String> pedidas = new ArrayList<>();
        private final Map<String, String> concedidas = new HashMap<>();
        private Status rechazo;

        /** reservar guarda la petición y responde como Inventario */
        @Override
        public Reserva reservar(String eventoId, String asientoId, String requestId, String compradorId) {
            pedidas.add(compradorId + "|" + requestId + "|" + asientoId);
            if (rechazo != null) {
                throw new ReservaFallidaException(rechazo, new Metadata(), null);
            }
            String id = concedidas.computeIfAbsent(compradorId + "|" + requestId,
                    c -> "reserva-" + (concedidas.size() + 1));
            return new Reserva(id, RELOJ.instant().plusSeconds(600));
        }
    }

    /** PublicadorFalso guarda lo publicado o lanza la falla configurada */
    private static final class PublicadorFalso implements PublicadorOrdenes {

        private final List<OrdenCreada> publicados = new ArrayList<>();
        private PublicacionFallidaException falla;

        /** publicar simula la confirmación de Kafka */
        @Override
        public Publicacion publicar(OrdenCreada evento) {
            if (falla != null) {
                throw falla;
            }
            publicados.add(evento);
            return new Publicacion("ordenes.creadas", 0, publicados.size() - 1, 1);
        }
    }
}
