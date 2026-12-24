package ticketera.ordenes.kafka;

import java.time.Duration;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;

import org.apache.kafka.clients.producer.Producer;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.clients.producer.RecordMetadata;
import org.apache.kafka.common.KafkaException;

import io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanKind;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.context.Context;
import io.opentelemetry.context.Scope;
import io.opentelemetry.context.propagation.TextMapPropagator;
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.dominio.OrdenCreada;

/**
 * PublicadorKafka escribe OrdenCreada con clave ordenId y espera la confirmación del broker. Abre el span PRODUCER
 * "send ordenes.creadas" como hijo del span activo y, con ese span activo, escribe su traceparent en los headers:
 * así Pagos continúa la misma traza
 */
public class PublicadorKafka implements PublicadorOrdenes {

    private final Producer<String, Object> productor;
    private final String topico;
    private final int versionEsquema;
    private final Duration espera;
    private final Tracer tracer;
    private final TextMapPropagator propagador;

    /** PublicadorKafka recibe el productor, el tópico, la versión del esquema, la espera y las piezas de trazas */
    public PublicadorKafka(Producer<String, Object> productor, String topico, int versionEsquema, Duration espera,
            Tracer tracer, TextMapPropagator propagador) {
        OrdenCreadaAvro.esquema(versionEsquema);
        this.productor = productor;
        this.topico = topico;
        this.versionEsquema = versionEsquema;
        this.espera = espera;
        this.tracer = tracer;
        this.propagador = propagador;
    }

    /** publicar devuelve dónde quedó el evento o lanza PublicacionFallidaException */
    @Override
    public Publicacion publicar(OrdenCreada evento) {
        ProducerRecord<String, Object> registro =
                new ProducerRecord<>(topico, evento.ordenId(), OrdenCreadaAvro.aRegistro(evento, versionEsquema));
        Span span = tracer.spanBuilder("send " + topico)
                .setSpanKind(SpanKind.PRODUCER)
                .setAttribute("messaging.system", "kafka")
                .setAttribute("messaging.operation.name", "send")
                .setAttribute("messaging.operation.type", "send")
                .setAttribute("messaging.destination.name", topico)
                .setAttribute("messaging.kafka.message.key", evento.ordenId())
                .startSpan();
        try (Scope ambito = span.makeCurrent()) {
            propagador.inject(Context.current(), registro.headers(), CabecerasKafka.ESCRITOR);
            RecordMetadata confirmacion = productor.send(registro).get(espera.toMillis(), TimeUnit.MILLISECONDS);
            span.setAttribute("messaging.destination.partition.id", String.valueOf(confirmacion.partition()));
            span.setAttribute("messaging.kafka.offset", confirmacion.offset());
            return new Publicacion(confirmacion.topic(), confirmacion.partition(), confirmacion.offset(),
                    versionEsquema);
        } catch (ExecutionException e) {
            throw marcar(span, traducir(e.getCause(), evento));
        } catch (KafkaException e) {
            throw marcar(span, traducir(e, evento));
        } catch (TimeoutException e) {
            throw marcar(span, new PublicacionFallidaException(Motivo.SIN_CONFIRMACION,
                    "Kafka no confirmó la orden " + evento.ordenId() + " en " + espera.toMillis() + " ms", e));
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw marcar(span, new PublicacionFallidaException(Motivo.SIN_CONFIRMACION,
                    "Se interrumpió la espera de confirmación de la orden " + evento.ordenId(), e));
        } finally {
            span.end();
        }
    }

    /** marcar deja el span en error con la excepción y la devuelve para lanzarla */
    private static PublicacionFallidaException marcar(Span span, PublicacionFallidaException falla) {
        span.recordException(falla);
        span.setStatus(StatusCode.ERROR, falla.motivo().name());
        return falla;
    }

    /** traducir distingue un 404 del Registry, que un reintento no arregla, de cualquier otro error */
    private PublicacionFallidaException traducir(Throwable error, OrdenCreada evento) {
        for (Throwable t = error; t != null; t = t.getCause()) {
            if (t instanceof RestClientException rest && rest.getStatus() == 404) {
                return new PublicacionFallidaException(Motivo.ESQUEMA_NO_REGISTRADO, "OrdenCreada v" + versionEsquema
                        + " no está registrado en " + topico + "-value: " + rest.getMessage(), error);
            }
        }
        return new PublicacionFallidaException(Motivo.SIN_CONFIRMACION,
                "No se pudo publicar la orden " + evento.ordenId() + ": " + error, error);
    }
}
