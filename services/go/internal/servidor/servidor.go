// servidor controla el ciclo de vida del servidor gRPC
package servidor

import (
	"context"
	"errors"
	"fmt"
	"net"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/health"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
)

// Ejecutar marca el servicio como listo, atiende hasta que se cancela el contexto y fuerza el cierre si se supera el plazo
func Ejecutar(ctx context.Context, escucha net.Listener, srv *grpc.Server, salud *health.Server, plazo time.Duration) error {
	marcarSalud(salud, healthpb.HealthCheckResponse_SERVING)

	resultado := make(chan error, 1)
	go func() { resultado <- srv.Serve(escucha) }()

	select {
	case err := <-resultado:
		srv.Stop()
		return errorDeServe(err)
	case <-ctx.Done():
	}

	salud.Shutdown()
	detener(srv, plazo)
	return errorDeServe(<-resultado)
}

// detener intenta un cierre ordenado y corta las conexiones si se supera el plazo
func detener(srv *grpc.Server, plazo time.Duration) {
	terminado := make(chan struct{})
	go func() {
		srv.GracefulStop()
		close(terminado)
	}()

	select {
	case <-terminado:
	case <-time.After(plazo):
		srv.Stop()
		<-terminado
	}
}

// errorDeServe descarta el aviso de servidor detenido y describe cualquier otro fallo
func errorDeServe(err error) error {
	if err == nil || errors.Is(err, grpc.ErrServerStopped) {
		return nil
	}
	return fmt.Errorf("el servidor dejó de atender: %w", err)
}
