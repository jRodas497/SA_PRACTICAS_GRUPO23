package ticketera.ordenes;

import java.time.Duration;

import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * PropiedadesOrdenes es la configuración del servicio, leída de variables de entorno en application.yml: Kafka, el
 * Registry, la versión de OrdenCreada, la espera de Kafka, la dirección y el plazo de Inventario y el comprador por
 * defecto
 */
@ConfigurationProperties("ordenes")
public record PropiedadesOrdenes(
        String kafkaBootstrapServers,
        String schemaRegistryUrl,
        String topico,
        int esquemaVersion,
        Duration esperaConfirmacion,
        String inventarioAddr,
        Duration inventarioPlazo,
        String compradorPorDefecto) {
}
