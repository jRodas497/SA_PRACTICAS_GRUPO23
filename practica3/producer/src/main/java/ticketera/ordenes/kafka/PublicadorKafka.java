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
import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.dominio.OrdenCreada;

// Adaptador Kafka del puerto de publicación: clave = ordenId, valor = OrdenCreada en Avro con el formato de
// Confluent. Espera la confirmación del broker (acks=all) con tiempo límite; sin confirmación no hay éxito
public class PublicadorKafka implements PublicadorOrdenes {

    private final Producer<String, Object> productor;
    private final String topico;
    private final int versionEsquema;
    private final Duration espera;

    public PublicadorKafka(Producer<String, Object> productor, String topico, int versionEsquema, Duration espera) {
        OrdenCreadaAvro.esquema(versionEsquema);
        this.productor = productor;
        this.topico = topico;
        this.versionEsquema = versionEsquema;
        this.espera = espera;
    }

    @Override
    public Publicacion publicar(OrdenCreada evento) {
        // La clave decide la partición: el mismo ordenId cae siempre en la misma y conserva su orden
        ProducerRecord<String, Object> registro =
                new ProducerRecord<>(topico, evento.ordenId(), OrdenCreadaAvro.aRegistro(evento, versionEsquema));
        try {
            RecordMetadata confirmacion = productor.send(registro).get(espera.toMillis(), TimeUnit.MILLISECONDS);
            return new Publicacion(confirmacion.topic(), confirmacion.partition(), confirmacion.offset(),
                    versionEsquema);
        } catch (ExecutionException e) {
            // El broker respondió con error o el cliente agotó sus reintentos (delivery.timeout.ms)
            throw traducir(e.getCause(), evento);
        } catch (KafkaException e) {
            // send() falla antes de enviar: serialización, Registry o productor cerrado
            throw traducir(e, evento);
        } catch (TimeoutException e) {
            // El envío sigue en curso y podría quedar escrito: por eso el cliente reintenta con la misma clave
            throw new PublicacionFallidaException(Motivo.SIN_CONFIRMACION,
                    "Kafka no confirmó la orden " + evento.ordenId() + " en " + espera.toMillis() + " ms", e);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new PublicacionFallidaException(Motivo.SIN_CONFIRMACION,
                    "Se interrumpió la espera de confirmación de la orden " + evento.ordenId(), e);
        }
    }

    // 404 del Registry: el esquema no está registrado en el subject del tópico y reintentar no lo arregla.
    // Cualquier otro error (broker, red, Registry caído) puede pasar con un reintento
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
