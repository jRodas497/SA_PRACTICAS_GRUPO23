package ticketera.plataforma.observabilidad;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.context.Scope;
import java.time.Clock;
import java.util.Map;
import ticketera.inventario.aplicacion.ReservarAsiento;
import ticketera.inventario.aplicacion.puertos.PublicadorEventos;
import ticketera.inventario.aplicacion.puertos.RepositorioAsientos;
import ticketera.inventario.aplicacion.puertos.RepositorioReservas;
import ticketera.inventario.aplicacion.puertos.Transacciones;
import ticketera.inventario.dominio.ErrorInventario;
import ticketera.inventario.dominio.Reserva;
import ticketera.plataforma.fallas.FallasControladas;

/**
 * ReservarAsientoInstrumentado envuelve el caso de uso en el span manual inventario.reservar_asiento, aplica ahí las
 * fallas controladas y cuenta el resultado en ticketera_reservations_total. La lógica de la reserva no cambia: el caso
 * de uso sigue sin conocer OpenTelemetry ni Micrometer.
 */
public class ReservarAsientoInstrumentado extends ReservarAsiento {

    /** SPAN es el nombre del span de negocio, con el formato servicio.operacion del acuerdo */
    public static final String SPAN = "inventario.reservar_asiento";

    /** RESERVAS es el contador de reservas por resultado */
    public static final String RESERVAS = "ticketera.reservations";

    /** CREADA es la reserva concedida, también cuando un reintento devuelve la que ya existía */
    public static final String CREADA = "created";

    /** NO_DISPONIBLE es el asiento que ya tiene otra reserva o está vendido */
    public static final String NO_DISPONIBLE = "unavailable";

    /** RECHAZADA es la petición inválida: asiento que no existe o request_id usado para otro asiento */
    public static final String RECHAZADA = "rejected";

    /** ERROR es la falla del servicio: base caída, error inesperado o falla controlada */
    public static final String ERROR = "error";

    private final Tracer tracer;
    private final FallasControladas fallas;
    private final Map<String, Counter> porResultado;

    /** ReservarAsientoInstrumentado recibe lo mismo que el caso de uso, más el tracer, las fallas y el registro */
    public ReservarAsientoInstrumentado(RepositorioAsientos asientos, RepositorioReservas reservas,
            PublicadorEventos eventos, Transacciones transacciones, Clock reloj, Tracer tracer,
            FallasControladas fallas, MeterRegistry registro) {
        super(asientos, reservas, eventos, transacciones, reloj);
        this.tracer = tracer;
        this.fallas = fallas;
        this.porResultado = Map.of(
                CREADA, contador(registro, CREADA),
                NO_DISPONIBLE, contador(registro, NO_DISPONIBLE),
                RECHAZADA, contador(registro, RECHAZADA),
                ERROR, contador(registro, ERROR));
    }

    /** ejecutar abre el span como hijo del span gRPC activo y lo cierra con el resultado */
    @Override
    public Reserva ejecutar(Solicitud solicitud) {
        Span span = tracer.spanBuilder(SPAN)
                .setAttribute("ticketera.evento_id", texto(solicitud.eventoId()))
                .setAttribute("ticketera.asiento_id", texto(solicitud.asientoId()))
                .setAttribute("ticketera.request_id", texto(solicitud.requestId()))
                .startSpan();
        try (Scope ambito = span.makeCurrent()) {
            fallas.aplicar("ReservarAsiento");
            Reserva reserva = super.ejecutar(solicitud);
            span.setAttribute("ticketera.reserva_id", reserva.reservaId().toString());
            terminar(span, CREADA);
            return reserva;
        } catch (ErrorInventario negocio) {
            String resultado = switch (negocio.motivo()) {
                case ASIENTO_NO_DISPONIBLE -> NO_DISPONIBLE;
                case ARGUMENTO_INVALIDO, NO_ENCONTRADO -> RECHAZADA;
                case RESERVA_NO_VIGENTE, TRANSICION_INVALIDA -> ERROR;
            };
            span.setAttribute("ticketera.motivo", negocio.motivo().name());
            if (ERROR.equals(resultado)) {
                span.setStatus(StatusCode.ERROR, negocio.motivo().name());
            }
            terminar(span, resultado);
            throw negocio;
        } catch (RuntimeException falla) {
            span.recordException(falla);
            span.setStatus(StatusCode.ERROR, falla.getClass().getSimpleName());
            terminar(span, ERROR);
            throw falla;
        } finally {
            span.end();
        }
    }

    /** terminar anota el resultado en el span y lo cuenta */
    private void terminar(Span span, String resultado) {
        span.setAttribute("ticketera.resultado", resultado);
        porResultado.get(resultado).increment();
    }

    /** contador registra la serie de un resultado desde el arranque, para que exista con valor cero */
    private static Counter contador(MeterRegistry registro, String resultado) {
        return Counter.builder(RESERVAS)
                .description("Reservas de asientos atendidas, por resultado")
                .tag("result", resultado)
                .register(registro);
    }

    /** texto evita atributos nulos, que OpenTelemetry descarta sin avisar */
    private static String texto(String valor) {
        return valor == null ? "" : valor;
    }
}
