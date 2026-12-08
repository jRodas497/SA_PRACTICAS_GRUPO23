package gt.usac.sa.benchmark.salud;

import io.grpc.BindableService;
import io.grpc.health.v1.HealthCheckResponse.ServingStatus;
import io.grpc.protobuf.services.HealthStatusManager;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/**
 * Servicio estándar grpc.health.v1.Health de grpc-java, igual al de las otras implementaciones.
 *
 * El health automático de Spring está desactivado (application.properties) porque deriva el
 * estado de Actuator y lo publica con un retraso inicial de 5 s, lo que alteraría la medición
 * de arranque. EstadoDeSalud cambia el estado según el ciclo de vida del servidor gRPC.
 */
@Configuration(proxyBeanMethods = false)
public class SaludGrpc {
    /** Nombre del servicio en el contrato; "" representa al servidor completo. */
    public static final String SERVICIO = "ticketera.v1.EventoService";

    @Bean
    HealthStatusManager administradorDeSalud() {
        var estado = new HealthStatusManager();
        // HealthStatusManager inicia "" en SERVING; queda NOT_SERVING hasta que el servidor escuche.
        estado.setStatus(HealthStatusManager.SERVICE_NAME_ALL_SERVICES, ServingStatus.NOT_SERVING);
        estado.setStatus(SERVICIO, ServingStatus.NOT_SERVING);
        return estado;
    }

    @Bean
    BindableService servicioDeSalud(HealthStatusManager estado) {
        return estado.getHealthService();
    }
}
