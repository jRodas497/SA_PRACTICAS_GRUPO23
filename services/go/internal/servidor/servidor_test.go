package servidor

import (
	"context"
	"net"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"

	"ticketera/eventos/gen/ticketerav1"
	"ticketera/eventos/internal/eventos"
	"ticketera/eventos/internal/servicio"
)

// rutaDataset es la ubicación del JSON compartido relativa a este paquete
const rutaDataset = "../../../../data/eventos.json"

// esperaMaxima es el tiempo límite de cada operación de las pruebas
const esperaMaxima = 5 * time.Second

// servicioBloqueado simula una consulta que no termina hasta que se corta la conexión
type servicioBloqueado struct {
	ticketerav1.UnimplementedEventoServiceServer
	iniciado chan struct{}
}

// ObtenerEvento avisa que recibió la solicitud y espera a que se cancele
func (s *servicioBloqueado) ObtenerEvento(ctx context.Context, _ *ticketerav1.ObtenerEventoRequest) (*ticketerav1.Evento, error) {
	close(s.iniciado)
	<-ctx.Done()
	return nil, ctx.Err()
}

// conectar crea un cliente real sobre la escucha en memoria
func conectar(t *testing.T, escucha *bufconn.Listener) *grpc.ClientConn {
	t.Helper()

	conexion, err := grpc.NewClient("passthrough:///bufconn",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return escucha.DialContext(ctx)
		}),
		grpc.WithTransportCredentials(insecure.NewCredentials()),
	)
	if err != nil {
		t.Fatalf("no se pudo crear el cliente: %v", err)
	}
	t.Cleanup(func() { conexion.Close() })

	return conexion
}

// iniciar levanta el servidor en memoria y devuelve una conexión, la cancelación y el resultado de Ejecutar
func iniciar(t *testing.T, implementacion ticketerav1.EventoServiceServer, plazo time.Duration) (*grpc.ClientConn, context.CancelFunc, <-chan error) {
	t.Helper()

	escucha := bufconn.Listen(1024 * 1024)
	srv := grpc.NewServer()
	ticketerav1.RegisterEventoServiceServer(srv, implementacion)
	salud := RegistrarSalud(srv)
	t.Cleanup(srv.Stop)

	ctx, cancelar := context.WithCancel(context.Background())
	t.Cleanup(cancelar)

	resultado := make(chan error, 1)
	go func() { resultado <- Ejecutar(ctx, escucha, srv, salud, plazo) }()

	return conectar(t, escucha), cancelar, resultado
}

// esperarCierre revisa que Ejecutar termine sin error dentro del tiempo límite
func esperarCierre(t *testing.T, resultado <-chan error) {
	t.Helper()
	select {
	case err := <-resultado:
		if err != nil {
			t.Fatalf("error inesperado: %v", err)
		}
	case <-time.After(esperaMaxima):
		t.Fatal("Ejecutar no terminó a tiempo")
	}
}

// TestEjecutar revisa los dos métodos con un cliente real y el cierre al cancelar el contexto
func TestEjecutar(t *testing.T) {
	repositorio, err := eventos.Cargar(rutaDataset)
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}
	conexion, cancelar, resultado := iniciar(t, servicio.Nuevo(repositorio), esperaMaxima)
	cliente := ticketerav1.NewEventoServiceClient(conexion)

	ctx, liberar := context.WithTimeout(context.Background(), esperaMaxima)
	defer liberar()

	evento, err := cliente.ObtenerEvento(ctx, &ticketerav1.ObtenerEventoRequest{Id: "EVT-0001"})
	if err != nil {
		t.Fatalf("ObtenerEvento falló: %v", err)
	}
	if evento.GetId() != "EVT-0001" {
		t.Fatalf("se obtuvo el ID %q, se esperaba EVT-0001", evento.GetId())
	}

	lista, err := cliente.ListarEventos(ctx, &ticketerav1.ListarEventosRequest{})
	if err != nil {
		t.Fatalf("ListarEventos falló: %v", err)
	}
	if len(lista.GetEventos()) != 50 {
		t.Fatalf("se obtuvieron %d eventos, se esperaban 50", len(lista.GetEventos()))
	}

	cancelar()
	esperarCierre(t, resultado)
}

// TestEjecutarFuerzaCierre revisa que se corten las solicitudes que superan el plazo
func TestEjecutarFuerzaCierre(t *testing.T) {
	bloqueado := &servicioBloqueado{iniciado: make(chan struct{})}
	conexion, cancelar, resultado := iniciar(t, bloqueado, 100*time.Millisecond)
	cliente := ticketerav1.NewEventoServiceClient(conexion)

	ctx, liberar := context.WithTimeout(context.Background(), 2*esperaMaxima)
	defer liberar()

	respuesta := make(chan error, 1)
	go func() {
		_, err := cliente.ObtenerEvento(ctx, &ticketerav1.ObtenerEventoRequest{Id: "EVT-0001"})
		respuesta <- err
	}()

	select {
	case <-bloqueado.iniciado:
	case <-time.After(esperaMaxima):
		t.Fatal("la solicitud no llegó al servidor")
	}

	cancelar()
	esperarCierre(t, resultado)

	if codigo := status.Code(<-respuesta); codigo != codes.Unavailable {
		t.Fatalf("se obtuvo el código %s, se esperaba %s", codigo, codes.Unavailable)
	}
}

// TestEjecutarFalloDeServe revisa que se informe un fallo al aceptar conexiones
func TestEjecutarFalloDeServe(t *testing.T) {
	escucha := bufconn.Listen(1024)
	escucha.Close()
	srv := grpc.NewServer()

	if err := Ejecutar(context.Background(), escucha, srv, RegistrarSalud(srv), esperaMaxima); err == nil {
		t.Fatal("se esperaba un error con la escucha cerrada")
	}
}
