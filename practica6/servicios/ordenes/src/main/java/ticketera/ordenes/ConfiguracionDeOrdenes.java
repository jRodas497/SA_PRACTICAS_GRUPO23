package ticketera.ordenes;

import java.time.Clock;

import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.Producer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import io.grpc.Grpc;
import io.grpc.InsecureChannelCredentials;
import io.grpc.ManagedChannel;
import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.api.trace.Tracer;
import io.prometheus.metrics.model.registry.PrometheusRegistry;
import ticketera.ordenes.aplicacion.CasoCrearOrden;
import ticketera.ordenes.aplicacion.CrearOrden;
import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.aplicacion.ReservasDeInventario;
import ticketera.ordenes.fallas.FallasControladas;
import ticketera.ordenes.grpc.OrdenesGrpcService;
import ticketera.ordenes.inventario.CanalDeInventario;
import ticketera.ordenes.inventario.ReservasEnInventario;
import ticketera.ordenes.kafka.ConfiguracionProductor;
import ticketera.ordenes.kafka.PublicadorKafka;
import ticketera.ordenes.observabilidad.ContadorDeOrdenes;
import ticketera.ordenes.observabilidad.CrearOrdenInstrumentado;

/** ConfiguracionDeOrdenes conecta el caso de uso con Inventario, Kafka y la instrumentación */
@Configuration(proxyBeanMethods = false)
@EnableConfigurationProperties(PropiedadesOrdenes.class)
public class ConfiguracionDeOrdenes {

    /** LOG deja en el arranque adónde se conecta el servicio */
    private static final Logger LOG = LoggerFactory.getLogger(ConfiguracionDeOrdenes.class);

    /** reloj da la fecha de cada evento */
    @Bean
    Clock reloj() {
        return Clock.systemUTC();
    }

    /** productorKafka crea el cliente de Kafka; no se conecta hasta la primera orden */
    @Bean(destroyMethod = "close")
    Producer<String, Object> productorKafka(PropiedadesOrdenes p) {
        return new KafkaProducer<>(ConfiguracionProductor.propiedades(
                p.kafkaBootstrapServers(), p.schemaRegistryUrl(), p.esperaConfirmacion()));
    }

    /** publicadorOrdenes escribe en el tópico con la versión de OrdenCreada configurada */
    @Bean
    PublicadorOrdenes publicadorOrdenes(Producer<String, Object> productor, PropiedadesOrdenes p, Tracer tracer,
            OpenTelemetry openTelemetry) {
        LOG.atInfo().addKeyValue("topico", p.topico()).addKeyValue("esquemaVersion", p.esquemaVersion())
                .addKeyValue("bootstrap", p.kafkaBootstrapServers())
                .log("Publicación de OrdenCreada configurada");
        return new PublicadorKafka(productor, p.topico(), p.esquemaVersion(), p.esperaConfirmacion(), tracer,
                openTelemetry.getPropagators().getTextMapPropagator());
    }

    /** canalInventario abre el canal gRPC sin TLS hacia INVENTARIO_ADDR, con el span CLIENT de OpenTelemetry */
    @Bean(destroyMethod = "shutdownNow")
    ManagedChannel canalInventario(PropiedadesOrdenes p, OpenTelemetry openTelemetry) {
        LOG.atInfo().addKeyValue("inventario", p.inventarioAddr()).addKeyValue("plazo", p.inventarioPlazo())
                .log("Cliente de Inventario configurado");
        return CanalDeInventario.instrumentado(
                Grpc.newChannelBuilder(p.inventarioAddr(), InsecureChannelCredentials.create()), openTelemetry);
    }

    /** reservasDeInventario llama a ReservarAsiento con el plazo configurado */
    @Bean
    ReservasDeInventario reservasDeInventario(ManagedChannel canalInventario, PropiedadesOrdenes p) {
        return new ReservasEnInventario(canalInventario, p.inventarioPlazo());
    }

    /** contadorDeOrdenes registra ticketera_orders_created_total en el mismo registro que expone el actuator */
    @Bean
    ContadorDeOrdenes contadorDeOrdenes(PrometheusRegistry registro,
            @Value("${management.metrics.tags.service}") String servicio) {
        return new ContadorDeOrdenes(registro, servicio);
    }

    /** crearOrden arma el caso de uso con su span manual, las fallas y la métrica de negocio */
    @Bean
    CasoCrearOrden crearOrden(ReservasDeInventario reservas, PublicadorOrdenes publicador, Clock reloj, Tracer tracer,
            FallasControladas fallas, ContadorDeOrdenes creadas) {
        return new CrearOrdenInstrumentado(new CrearOrden(reservas, publicador, reloj), tracer, fallas, creadas);
    }

    /** ordenesGrpcService es el servicio gRPC que registra Spring gRPC */
    @Bean
    OrdenesGrpcService ordenesGrpcService(CasoCrearOrden crearOrden, PropiedadesOrdenes p) {
        return new OrdenesGrpcService(crearOrden, p.compradorPorDefecto());
    }
}
