package ticketera.inventario.aplicacion;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.assertj.core.api.Assertions.tuple;

import ch.qos.logback.classic.Level;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.protobuf.StatusProto;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.context.Scope;
import io.opentelemetry.sdk.trace.data.SpanData;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import ticketera.inventario.aplicacion.InicializarAsientos.DatosAsiento;
import ticketera.inventario.aplicacion.ReservarAsiento.Solicitud;
import ticketera.inventario.dominio.ErrorInventario;
import ticketera.inventario.dominio.Reserva;
import ticketera.plataforma.fallas.FallasControladas;
import ticketera.plataforma.fallas.PropiedadesDeFallas;
import ticketera.plataforma.observabilidad.ReservarAsientoInstrumentado;
import ticketera.plataforma.observabilidad.TrazasDePrueba;
import ticketera.plataforma.seguridad.RegistroCapturado;

/** ReservarAsientoInstrumentadoTest comprueba el span de negocio, la métrica de reservas y las fallas controladas */
class ReservarAsientoInstrumentadoTest {

    private final InventarioEnMemoria memoria = new InventarioEnMemoria();
    private final RelojControlable reloj = new RelojControlable(Instant.parse("2026-12-21T20:00:00Z"));
    private final SimpleMeterRegistry registro = new SimpleMeterRegistry();
    private final TrazasDePrueba trazas = new TrazasDePrueba();
    private final List<Duration> esperas = new ArrayList<>();

    /** estadio siembra dos asientos de un evento */
    @BeforeEach
    void estadio() {
        new InicializarAsientos(memoria, memoria).ejecutar("evento-1", List.of(
                new DatosAsiento("A-1-1", "zona-a", "A", "1", 1),
                new DatosAsiento("A-1-2", "zona-a", "A", "1", 2)));
    }

    /** cerrar cierra el SDK */
    @AfterEach
    void cerrar() {
        trazas.close();
    }

    /** laReservaQuedaEnUnSpanHijoDelActivo verifica nombre, padre, atributos y la serie created */
    @Test
    void laReservaQuedaEnUnSpanHijoDelActivo() {
        Span padre = trazas.sdk().getTracer("prueba").spanBuilder("grpc").startSpan();
        Reserva reserva;
        try (Scope ambito = padre.makeCurrent()) {
            reserva = sinFallas().ejecutar(new Solicitud("comprador-1", "evento-1", "A-1-1", "req-1"));
        } finally {
            padre.end();
        }

        SpanData span = spanDeNegocio();
        assertThat(span.getParentSpanId()).isEqualTo(padre.getSpanContext().getSpanId());
        assertThat(span.getTraceId()).isEqualTo(padre.getSpanContext().getTraceId());
        assertThat(span.getAttributes().asMap()).extractingFromEntries(entrada -> entrada.getKey().getKey(),
                entrada -> String.valueOf(entrada.getValue()))
                .contains(
                        tuple("ticketera.evento_id", "evento-1"),
                        tuple("ticketera.asiento_id", "A-1-1"),
                        tuple("ticketera.request_id", "req-1"),
                        tuple("ticketera.reserva_id", reserva.reservaId().toString()),
                        tuple("ticketera.resultado", "created"));
        assertThat(span.getStatus().getStatusCode()).isEqualTo(StatusCode.UNSET);
        assertThat(contadas()).containsEntry("created", 1.0).containsEntry("unavailable", 0.0)
                .containsEntry("rejected", 0.0).containsEntry("error", 0.0);
    }

    /** unAsientoOcupadoEsUnResultadoDeNegocioNoUnError verifica la serie unavailable y el span sin estado de error */
    @Test
    void unAsientoOcupadoEsUnResultadoDeNegocioNoUnError() {
        ReservarAsiento reservar = sinFallas();
        reservar.ejecutar(new Solicitud("comprador-1", "evento-1", "A-1-1", "req-1"));

        assertThatThrownBy(() -> reservar.ejecutar(new Solicitud("comprador-2", "evento-1", "A-1-1", "req-2")))
                .isInstanceOf(ErrorInventario.class);

        SpanData segundo = trazas.terminados().get(1);
        assertThat(segundo.getStatus().getStatusCode()).isEqualTo(StatusCode.UNSET);
        assertThat(segundo.getAttributes().asMap().toString()).contains("ASIENTO_NO_DISPONIBLE", "unavailable");
        assertThat(contadas()).containsEntry("created", 1.0).containsEntry("unavailable", 1.0);
    }

    /** unAsientoQueNoExisteSeRechaza verifica la serie rejected */
    @Test
    void unAsientoQueNoExisteSeRechaza() {
        assertThatThrownBy(() -> sinFallas().ejecutar(new Solicitud("comprador-1", "evento-1", "Z-9-9", "req-1")))
                .isInstanceOf(ErrorInventario.class);

        assertThat(contadas()).containsEntry("rejected", 1.0).containsEntry("error", 0.0);
    }

    /** laLatenciaControladaQuedaEnElSpanYEnElLog verifica la espera, el evento del span y el log con su trace_id */
    @Test
    void laLatenciaControladaQuedaEnElSpanYEnElLog() {
        ReservarAsiento reservar = conFallas(new PropiedadesDeFallas(Duration.ofMillis(1500), 0), 0.5);

        try (RegistroCapturado registros = new RegistroCapturado("ticketera.plataforma.fallas")) {
            reservar.ejecutar(new Solicitud("comprador-1", "evento-1", "A-1-1", "req-1"));

            assertThat(registros.eventos(Level.WARN)).singleElement().satisfies(evento ->
                    assertThat(evento.getFormattedMessage())
                            .isEqualTo("Latencia controlada de 1500 ms antes de ReservarAsiento (FALLA_LATENCIA=PT1.5S)"));
        }
        assertThat(esperas).containsExactly(Duration.ofMillis(1500));
        assertThat(spanDeNegocio().getEvents()).singleElement()
                .satisfies(evento -> assertThat(evento.getName()).isEqualTo("falla.latencia"));
        assertThat(contadas()).containsEntry("created", 1.0);
    }

    /** elErrorControladoEsInternalYQuedaEnElSpan verifica el código, la razón, el estado del span y la serie error */
    @Test
    void elErrorControladoEsInternalYQuedaEnElSpan() {
        ReservarAsiento reservar = conFallas(new PropiedadesDeFallas(Duration.ZERO, 0.3), 0.29);

        try (RegistroCapturado registros = new RegistroCapturado("ticketera.plataforma.fallas")) {
            assertThatThrownBy(() -> reservar.ejecutar(new Solicitud("comprador-1", "evento-1", "A-1-1", "req-1")))
                    .isInstanceOfSatisfying(StatusRuntimeException.class, falla -> {
                        assertThat(falla.getStatus().getCode()).isEqualTo(Status.Code.INTERNAL);
                        assertThat(StatusProto.fromThrowable(falla).getDetails(0).toString())
                                .contains(FallasControladas.RAZON);
                    });

            assertThat(registros.eventos(Level.WARN)).singleElement().satisfies(evento ->
                    assertThat(evento.getFormattedMessage())
                            .isEqualTo("Error controlado en ReservarAsiento (FALLA_TASA_ERRORES=0.3)"));
        }
        assertThat(spanDeNegocio().getStatus().getStatusCode()).isEqualTo(StatusCode.ERROR);
        assertThat(memoria.buscar("evento-1", "A-1-1")).get().returns(null, asiento -> asiento.reservaId());
        assertThat(contadas()).containsEntry("error", 1.0).containsEntry("created", 0.0);
    }

    /** fueraDeLaTasaNoFalla verifica que el azar decide qué operaciones fallan */
    @Test
    void fueraDeLaTasaNoFalla() {
        conFallas(new PropiedadesDeFallas(Duration.ZERO, 0.3), 0.30)
                .ejecutar(new Solicitud("comprador-1", "evento-1", "A-1-1", "req-1"));

        assertThat(contadas()).containsEntry("created", 1.0).containsEntry("error", 0.0);
    }

    /** sinFallas arma el caso instrumentado con los valores seguros */
    private ReservarAsiento sinFallas() {
        return conFallas(PropiedadesDeFallas.sinFallas(), 0.0);
    }

    /** conFallas arma el caso instrumentado con un azar fijo y una espera que solo se anota */
    private ReservarAsiento conFallas(PropiedadesDeFallas propiedades, double azar) {
        FallasControladas fallas = new FallasControladas(propiedades, () -> azar, esperas::add);
        return new ReservarAsientoInstrumentado(memoria, memoria, memoria, memoria, reloj,
                trazas.sdk().getTracer("prueba"), fallas, registro);
    }

    /** spanDeNegocio devuelve el único span de la reserva */
    private SpanData spanDeNegocio() {
        return trazas.terminados().stream()
                .filter(span -> span.getName().equals(ReservarAsientoInstrumentado.SPAN))
                .reduce((primero, segundo) -> {
                    throw new AssertionError("Hay más de un span de reserva");
                })
                .orElseThrow();
    }

    /** contadas lee ticketera_reservations_total por resultado */
    private Map<String, Double> contadas() {
        Map<String, Double> porResultado = new TreeMap<>();
        registro.find(ReservarAsientoInstrumentado.RESERVAS).counters()
                .forEach(contador -> porResultado.put(contador.getId().getTag("result"), contador.count()));
        return porResultado;
    }
}
