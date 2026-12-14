package ticketera.ordenes;

import java.time.Duration;

import org.springframework.boot.context.properties.ConfigurationProperties;

// Configuración del productor; los valores vienen de variables de entorno (ver application.properties)
@ConfigurationProperties("ordenes")
public record PropiedadesOrdenes(
        // Direcciones del bootstrap de Kafka (Service de Strimzi), por ejemplo ticketera-kafka-bootstrap:9092
        String kafkaBootstrapServers,
        // URL de la API compatible con Confluent del Registry, por ejemplo http://apicurio:8080/apis/ccompat/v7
        String schemaRegistryUrl,
        // Tópico donde se publica OrdenCreada
        String topico,
        // Versión de OrdenCreada con la que escribe este productor: 1 o 2
        int esquemaVersion,
        // Cuánto espera CrearOrden la confirmación de Kafka antes de responder UNAVAILABLE
        Duration esperaConfirmacion) {
}
