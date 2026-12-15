package ticketera.ordenes;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Duration;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.boot.test.context.SpringBootTest;

import ticketera.ordenes.aplicacion.PublicadorOrdenes;
import ticketera.ordenes.grpc.OrdenesGrpcService;
import ticketera.ordenes.kafka.PublicadorKafka;

// La aplicación arranca solo con la configuración por entorno; Kafka no se contacta hasta la primera orden
@SpringBootTest(properties = {"spring.grpc.server.port=0", "KAFKA_BOOTSTRAP_SERVERS=127.0.0.1:1",
        "SCHEMA_REGISTRY_URL=mock://arranque"})
class ArranqueTest {

    @Autowired
    private PropiedadesOrdenes propiedades;

    @Autowired
    private PublicadorOrdenes publicador;

    @Autowired
    private OrdenesGrpcService servicio;

    @Test
    void arrancaConValoresPorDefectoYElPublicadorKafka() {
        assertThat(propiedades.topico()).isEqualTo("ordenes.creadas");
        assertThat(propiedades.esquemaVersion()).isEqualTo(1);
        assertThat(propiedades.esperaConfirmacion()).isEqualTo(Duration.ofSeconds(10));
        assertThat(publicador).isInstanceOf(PublicadorKafka.class);
        assertThat(servicio).isNotNull();
    }

    @Test
    void versionDeEsquemaDesconocidaImpideArrancar() {
        SpringApplicationBuilder app = new SpringApplicationBuilder(ProductorOrdenesApplication.class).properties(
                "spring.grpc.server.port=0", "KAFKA_BOOTSTRAP_SERVERS=127.0.0.1:1",
                "SCHEMA_REGISTRY_URL=mock://arranque", "ORDEN_ESQUEMA_VERSION=3");

        assertThatThrownBy(app::run).hasRootCauseMessage("La versión de OrdenCreada debe ser 1 o 2, no 3");
    }

    @Test
    void sinBootstrapDeKafkaNoArranca() {
        SpringApplicationBuilder app = new SpringApplicationBuilder(ProductorOrdenesApplication.class)
                .properties("spring.grpc.server.port=0", "SCHEMA_REGISTRY_URL=mock://arranque");

        assertThatThrownBy(app::run).rootCause().hasMessageContaining("KAFKA_BOOTSTRAP_SERVERS");
    }
}
