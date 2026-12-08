package servidor

import (
	"context"
	"testing"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"

	"ticketera/eventos/gen/ticketerav1"
)

// servicioDeEventos es el nombre que el contrato exige en el health check
const servicioDeEventos = "ticketera.v1.EventoService"

// revisarEstado comprueba que Health/Check informe el estado esperado para los dos nombres
func revisarEstado(ctx context.Context, t *testing.T, cliente healthpb.HealthClient, esperado healthpb.HealthCheckResponse_ServingStatus) {
	t.Helper()
	for _, nombre := range []string{"", servicioDeEventos} {
		respuesta, err := cliente.Check(ctx, &healthpb.HealthCheckRequest{Service: nombre})
		if err != nil {
			t.Fatalf("Check de %q falló: %v", nombre, err)
		}
		if respuesta.GetStatus() != esperado {
			t.Fatalf("%q informó %s, se esperaba %s", nombre, respuesta.GetStatus(), esperado)
		}
	}
}

// recibirEstado comprueba que el siguiente aviso de Health/Watch sea el esperado
func recibirEstado(t *testing.T, observador healthpb.Health_WatchClient, esperado healthpb.HealthCheckResponse_ServingStatus) {
	t.Helper()
	respuesta, err := observador.Recv()
	if err != nil {
		t.Fatalf("Watch falló: %v", err)
	}
	if respuesta.GetStatus() != esperado {
		t.Fatalf("Watch informó %s, se esperaba %s", respuesta.GetStatus(), esperado)
	}
}

// TestSaludAntesDeEstarListo revisa los dos nombres en NOT_SERVING y el rechazo de un nombre desconocido
func TestSaludAntesDeEstarListo(t *testing.T) {
	escucha := bufconn.Listen(1024 * 1024)
	srv := grpc.NewServer()
	RegistrarSalud(srv)
	t.Cleanup(srv.Stop)
	go srv.Serve(escucha)
	cliente := healthpb.NewHealthClient(conectar(t, escucha))

	ctx, liberar := context.WithTimeout(context.Background(), esperaMaxima)
	defer liberar()

	revisarEstado(ctx, t, cliente, healthpb.HealthCheckResponse_NOT_SERVING)

	_, err := cliente.Check(ctx, &healthpb.HealthCheckRequest{Service: "otro"})
	if codigo := status.Code(err); codigo != codes.NotFound {
		t.Fatalf("se obtuvo el código %s, se esperaba %s", codigo, codes.NotFound)
	}
}

// TestSaludDuranteElCiclo revisa que se informe SERVING al ejecutar y NOT_SERVING al iniciar el apagado
func TestSaludDuranteElCiclo(t *testing.T) {
	conexion, cancelar, resultado := iniciar(t, ticketerav1.UnimplementedEventoServiceServer{}, 2*esperaMaxima)
	cliente := healthpb.NewHealthClient(conexion)

	ctx, liberar := context.WithTimeout(context.Background(), esperaMaxima)
	defer liberar()

	revisarEstado(ctx, t, cliente, healthpb.HealthCheckResponse_SERVING)

	_, err := cliente.Check(ctx, &healthpb.HealthCheckRequest{Service: "otro"})
	if codigo := status.Code(err); codigo != codes.NotFound {
		t.Fatalf("se obtuvo el código %s, se esperaba %s", codigo, codes.NotFound)
	}

	var observadores []healthpb.Health_WatchClient
	for _, nombre := range []string{"", servicioDeEventos} {
		observador, err := cliente.Watch(ctx, &healthpb.HealthCheckRequest{Service: nombre})
		if err != nil {
			t.Fatalf("Watch de %q falló: %v", nombre, err)
		}
		recibirEstado(t, observador, healthpb.HealthCheckResponse_SERVING)
		observadores = append(observadores, observador)
	}

	cancelar()
	for _, observador := range observadores {
		recibirEstado(t, observador, healthpb.HealthCheckResponse_NOT_SERVING)
	}

	liberar()
	esperarCierre(t, resultado)
}
