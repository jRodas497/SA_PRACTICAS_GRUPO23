package ticketera.ordenes;

import java.time.Clock;

import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.Producer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.ConfigurationPropertiesScan;
import org.springframework.context.annotation.Bean;

import ticketera.ordenes.aplicacion.CrearOrden;
import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.grpc.OrdenesGrpcService;
import ticketera.ordenes.kafka.ConfiguracionProductor;
import ticketera.ordenes.kafka.PublicadorKafka;

// Productor de órdenes: servidor gRPC OrdenesService que publica OrdenCreada en Kafka
@SpringBootApplication
@ConfigurationPropertiesScan
public class ProductorOrdenesApplication {

    private static final Logger log = LoggerFactory.getLogger(ProductorOrdenesApplication.class);

    public static void main(String[] args) {
        SpringApplication.run(ProductorOrdenesApplication.class, args);
    }

    @Bean
    Clock reloj() {
        return Clock.systemUTC();
    }

    // KafkaProducer registra en el log "ProducerConfig values" con la configuración efectiva (acks, idempotencia)
    @Bean
    Producer<String, Object> productorKafka(PropiedadesOrdenes p) {
        return new KafkaProducer<>(ConfiguracionProductor.propiedades(
                p.kafkaBootstrapServers(), p.schemaRegistryUrl(), p.esperaConfirmacion()));
    }

    @Bean
    PublicadorOrdenes publicadorOrdenes(Producer<String, Object> productor, PropiedadesOrdenes p) {
        PublicadorKafka publicador =
                new PublicadorKafka(productor, p.topico(), p.esquemaVersion(), p.esperaConfirmacion());
        log.info("Publicando OrdenCreada v{} en {} (bootstrap {}, registry {}, espera {})", p.esquemaVersion(),
                p.topico(), p.kafkaBootstrapServers(), p.schemaRegistryUrl(), p.esperaConfirmacion());
        return publicador;
    }

    @Bean
    CrearOrden crearOrden(PublicadorOrdenes publicador, Clock reloj) {
        return new CrearOrden(publicador, reloj);
    }

    // Spring gRPC registra en el servidor todo bean que sea un servicio gRPC
    @Bean
    OrdenesGrpcService ordenesGrpcService(CrearOrden crearOrden) {
        return new OrdenesGrpcService(crearOrden);
    }
}
