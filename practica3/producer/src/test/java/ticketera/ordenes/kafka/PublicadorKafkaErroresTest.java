package ticketera.ordenes.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowableOfType;
import static ticketera.ordenes.kafka.FixturesOrden.ORDEN_V1;

import java.time.Duration;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;

import org.apache.kafka.clients.producer.MockProducer;
import org.apache.kafka.common.KafkaException;
import org.apache.kafka.common.errors.NotEnoughReplicasException;
import org.apache.kafka.common.serialization.Serializer;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import ticketera.ordenes.aplicacion.PublicacionFallidaException;
import ticketera.ordenes.aplicacion.PublicacionFallidaException.Motivo;
import ticketera.ordenes.aplicacion.PublicadorOrdenes.Publicacion;

// Ningún error de Kafka ni del Registry se presenta como éxito; cada uno sale con su motivo
class PublicadorKafkaErroresTest {

    private static final String TOPICO = "ordenes.creadas";
    private static final Duration ESPERA = Duration.ofSeconds(5);

    private final RegistryEnMemoria registry = new RegistryEnMemoria();

    @AfterEach
    void limpiar() {
        registry.close();
    }

    private static MockProducer<String, Object> productor(boolean confirmaSolo, Serializer<Object> valor) {
        return new MockProducer<>(confirmaSolo, null, new StringSerializer(), valor);
    }

    @Test
    void esquemaNoRegistradoNoSePublica() {
        MockProducer<String, Object> productor = productor(true, registry.cable());

        PublicacionFallidaException error = catchThrowableOfType(PublicacionFallidaException.class,
                () -> new PublicadorKafka(productor, TOPICO, 1, ESPERA).publicar(ORDEN_V1));

        assertThat(error.motivo()).isEqualTo(Motivo.ESQUEMA_NO_REGISTRADO);
        assertThat(productor.history()).isEmpty();
    }

    // Con acks=all el líder responde NotEnoughReplicas si hay menos réplicas sincronizadas que min.insync.replicas
    @Test
    void errorDelBrokerNoSePresentaComoExito() throws Exception {
        registry.registrar(1);
        MockProducer<String, Object> productor = productor(false, registry.cable());
        PublicadorKafka publicador = new PublicadorKafka(productor, TOPICO, 1, ESPERA);

        CompletableFuture<Publicacion> intento = CompletableFuture.supplyAsync(() -> publicador.publicar(ORDEN_V1));
        esperarEnvio(productor);
        productor.errorNext(new NotEnoughReplicasException("ISR menor que min.insync.replicas"));

        ExecutionException fallo = catchThrowableOfType(ExecutionException.class,
                () -> intento.get(5, TimeUnit.SECONDS));
        assertThat(fallo.getCause()).isInstanceOf(PublicacionFallidaException.class)
                .hasRootCauseInstanceOf(NotEnoughReplicasException.class);
        assertThat(((PublicacionFallidaException) fallo.getCause()).motivo()).isEqualTo(Motivo.SIN_CONFIRMACION);
    }

    @Test
    void sinConfirmacionDentroDelTiempoLimiteNoSePresentaComoExito() throws Exception {
        registry.registrar(1);
        PublicadorKafka publicador =
                new PublicadorKafka(productor(false, registry.cable()), TOPICO, 1, Duration.ofMillis(100));

        PublicacionFallidaException error =
                catchThrowableOfType(PublicacionFallidaException.class, () -> publicador.publicar(ORDEN_V1));

        assertThat(error.motivo()).isEqualTo(Motivo.SIN_CONFIRMACION);
        assertThat(error).hasMessageContaining(ORDEN_V1.ordenId());
    }

    @Test
    void errorAlEnviarNoSePresentaComoExito() throws Exception {
        registry.registrar(1);
        MockProducer<String, Object> productor = productor(true, registry.cable());
        productor.sendException = new KafkaException("productor sin conexión");

        PublicacionFallidaException error = catchThrowableOfType(PublicacionFallidaException.class,
                () -> new PublicadorKafka(productor, TOPICO, 1, ESPERA).publicar(ORDEN_V1));

        assertThat(error.motivo()).isEqualTo(Motivo.SIN_CONFIRMACION);
    }

    // Registry caído: puede volver, así que el cliente debe reintentar (UNAVAILABLE), no corregir la solicitud
    @Test
    void registryInalcanzableNoSePresentaComoExito() {
        MockProducer<String, Object> productor =
                productor(true, RegistryEnMemoria.serializador("http://127.0.0.1:1"));

        PublicacionFallidaException error = catchThrowableOfType(PublicacionFallidaException.class,
                () -> new PublicadorKafka(productor, TOPICO, 1, ESPERA).publicar(ORDEN_V1));

        assertThat(error.motivo()).isEqualTo(Motivo.SIN_CONFIRMACION);
    }

    private static void esperarEnvio(MockProducer<String, Object> productor) throws InterruptedException {
        long limite = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (productor.history().isEmpty() && System.nanoTime() < limite) {
            Thread.sleep(5);
        }
        assertThat(productor.history()).hasSize(1);
    }
}
