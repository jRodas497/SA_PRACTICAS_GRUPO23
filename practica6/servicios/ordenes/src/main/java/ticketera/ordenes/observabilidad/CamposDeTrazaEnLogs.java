package ticketera.ordenes.observabilidad;

import java.util.function.Function;

import org.springframework.boot.json.JsonWriter.Members;
import org.springframework.boot.logging.structured.StructuredLoggingJsonMembersCustomizer;

import ch.qos.logback.classic.spi.ILoggingEvent;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanContext;

/** CamposDeTrazaEnLogs agrega trace_id y span_id del span activo a cada línea JSON; sin span no aparecen */
public class CamposDeTrazaEnLogs implements StructuredLoggingJsonMembersCustomizer<ILoggingEvent> {

    /** customize agrega los dos campos solo cuando hay un span válido */
    @Override
    public void customize(Members<ILoggingEvent> campos) {
        campos.add("trace_id", () -> delSpanActivo(SpanContext::getTraceId)).whenNotNull();
        campos.add("span_id", () -> delSpanActivo(SpanContext::getSpanId)).whenNotNull();
    }

    /** delSpanActivo devuelve el dato pedido del span en curso, o null si no hay ninguno */
    private static String delSpanActivo(Function<SpanContext, String> dato) {
        SpanContext contexto = Span.current().getSpanContext();
        return contexto.isValid() ? dato.apply(contexto) : null;
    }
}
