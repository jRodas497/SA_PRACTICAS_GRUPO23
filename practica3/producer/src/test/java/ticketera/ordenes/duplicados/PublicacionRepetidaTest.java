package ticketera.ordenes.duplicados;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.concurrent.atomic.AtomicInteger;

import org.junit.jupiter.api.Test;

import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.aplicacion.PublicadorFalso;
import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;
import ticketera.ordenes.aplicacion.SolicitudInvalidaException;
import ticketera.ordenes.dominio.OrdenCreada;

// La herramienta repite CrearOrden con la misma solicitud y el reloj congelado: N eventos idénticos, misma clave
class PublicacionRepetidaTest {

    private static final String CLAVE = "idem-prueba-0001";
    private static final String ORDEN_ID = OrdenCreada.ordenIdPara(CLAVE);

    private final PublicadorFalso publicador = new PublicadorFalso();

    @Test
    void publicaNVecesElMismoEventoConElOrdenIdDeLaClave() {
        ResultadoDuplicados r =
                PublicacionRepetida.ejecutar(publicador, new RelojQueAvanza(), new OpcionesDuplicados(100, CLAVE, 1));

        assertThat(publicador.publicados).hasSize(100).containsOnly(publicador.publicados.get(0));
        assertThat(publicador.publicados.get(0).ordenId()).isEqualTo(ORDEN_ID);
        assertThat(r).isEqualTo(new ResultadoDuplicados(ORDEN_ID, CLAVE, 100, 100, 1, 0L, 99L, null));
        assertThat(r.exitoso()).isTrue();
    }

    @Test
    void usaUnaOrdenDePruebaYEnV2AgregaMetodoPago() {
        PublicacionRepetida.ejecutar(publicador, new RelojQueAvanza(), new OpcionesDuplicados(1, CLAVE, 1));
        PublicacionRepetida.ejecutar(publicador, new RelojQueAvanza(), new OpcionesDuplicados(1, CLAVE, 2));

        assertThat(publicador.publicados.get(0).eventoId()).isEqualTo("EVT-PRUEBA-DUPLICADOS");
        assertThat(publicador.publicados.get(0).metodoPago()).isNull();
        assertThat(publicador.publicados.get(1).metodoPago()).isEqualTo("TARJETA");
    }

    // Sin confirmación no hay éxito: se detiene en el primer fallo y no sigue enviando
    @Test
    void seDetieneEnElPrimerFalloConLoConfirmadoHastaAhi() {
        AtomicInteger llamadas = new AtomicInteger();
        PublicadorOrdenes fallaEnLaCuarta = evento -> {
            int n = llamadas.incrementAndGet();
            if (n == 4) {
                throw new PublicacionFallidaException(Motivo.SIN_CONFIRMACION, "Kafka no confirmó", null);
            }
            return new Publicacion("ordenes.creadas", 2, 10 + n, 1);
        };

        ResultadoDuplicados r =
                PublicacionRepetida.ejecutar(fallaEnLaCuarta, new RelojQueAvanza(), new OpcionesDuplicados(100, CLAVE, 1));

        assertThat(llamadas).hasValue(4);
        assertThat(r).isEqualTo(
                new ResultadoDuplicados(ORDEN_ID, CLAVE, 4, 3, 2, 11L, 13L, "SIN_CONFIRMACION: Kafka no confirmó"));
        assertThat(r.exitoso()).isFalse();
    }

    @Test
    void esquemaNoRegistradoSinNingunaConfirmacion() {
        publicador.fallarCon(new PublicacionFallidaException(Motivo.ESQUEMA_NO_REGISTRADO, "v1 no registrado", null));

        ResultadoDuplicados r =
                PublicacionRepetida.ejecutar(publicador, new RelojQueAvanza(), new OpcionesDuplicados(100, CLAVE, 1));

        assertThat(r).isEqualTo(new ResultadoDuplicados(ORDEN_ID, CLAVE, 1, 0, null, null, null,
                "ESQUEMA_NO_REGISTRADO: v1 no registrado"));
    }

    // La clave pasa por las mismas reglas que en una solicitud gRPC; si no las cumple no se publica nada
    @Test
    void claveInvalidaNoPublicaNada() {
        assertThatThrownBy(() -> PublicacionRepetida.ejecutar(publicador, new RelojQueAvanza(),
                new OpcionesDuplicados(100, "corta", 1)))
                .isInstanceOf(SolicitudInvalidaException.class)
                .hasMessageStartingWith("idempotency_key:");
        assertThat(publicador.publicados).isEmpty();
    }

    // Avanza un segundo en cada lectura: si la herramienta no congela el reloj, cada evento tendría otra fecha
    private static final class RelojQueAvanza extends Clock {

        private Instant ahora = Instant.parse("2026-12-14T15:00:00Z");

        @Override
        public Instant instant() {
            ahora = ahora.plusSeconds(1);
            return ahora;
        }

        @Override
        public ZoneId getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(ZoneId zona) {
            return this;
        }
    }
}
