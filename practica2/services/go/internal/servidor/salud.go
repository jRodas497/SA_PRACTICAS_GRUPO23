package servidor

import (
	"google.golang.org/grpc"
	"google.golang.org/grpc/health"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"

	"ticketera/eventos/gen/ticketerav1"
)

// RegistrarSalud agrega el health check estándar al servidor con los dos nombres en NOT_SERVING
func RegistrarSalud(srv *grpc.Server) *health.Server {
	salud := health.NewServer()
	marcarSalud(salud, healthpb.HealthCheckResponse_NOT_SERVING)
	healthpb.RegisterHealthServer(srv, salud)
	return salud
}

// marcarSalud asigna el mismo estado al nombre global y al servicio de eventos
func marcarSalud(salud *health.Server, estado healthpb.HealthCheckResponse_ServingStatus) {
	salud.SetServingStatus("", estado)
	salud.SetServingStatus(ticketerav1.EventoService_ServiceDesc.ServiceName, estado)
}
