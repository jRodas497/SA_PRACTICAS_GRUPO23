package gt.usac.sa.benchmark.salud;

import gt.usac.sa.benchmark.data.EventosMemoria;
import io.grpc.health.v1.HealthCheckResponse.ServingStatus;
import io.grpc.protobuf.services.HealthStatusManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.event.EventListener;
import org.springframework.grpc.server.lifecycle.GrpcServerShutdownEvent;
import org.springframework.grpc.server.lifecycle.GrpcServerStartedEvent;
import org.springframework.stereotype.Component;

/**
 * SERVING solo cuando el servidor gRPC ya escucha. Los datos están cargados antes porque
 * EventosMemoria es una dependencia de este componente y Spring la construye primero.
 */
@Component
public class EstadoDeSalud {
    private static final Logger LOG = LoggerFactory.getLogger(EstadoDeSalud.class);
    private final HealthStatusManager estado;
    private final EventosMemoria eventos;

    public EstadoDeSalud(HealthStatusManager estado, EventosMemoria eventos) {
        this.estado = estado;
        this.eventos = eventos;
    }

    @EventListener
    void alEscuchar(GrpcServerStartedEvent evento) {
        estado.setStatus(HealthStatusManager.SERVICE_NAME_ALL_SERVICES, ServingStatus.SERVING);
        estado.setStatus(SaludGrpc.SERVICIO, ServingStatus.SERVING);
        LOG.info("SERVING: {} eventos en memoria, puerto {}", eventos.total(), evento.getPort());
    }

    @EventListener
    void alDetener(GrpcServerShutdownEvent evento) {
        // NOT_SERVING para todos los servicios; ya no se acepta volver a SERVING.
        estado.enterTerminalState();
    }
}
