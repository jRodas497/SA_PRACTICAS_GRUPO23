package servicio

import (
	"context"
	"fmt"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"

	"ticketera/eventos/gen/ticketerav1"
	"ticketera/eventos/internal/eventos"
)

// rutaDataset es la ubicación del JSON compartido relativa a este paquete
const rutaDataset = "../../../../data/eventos.json"

// nuevoServicio crea el servicio con el JSON compartido
func nuevoServicio(t *testing.T) *Servicio {
	t.Helper()
	repositorio, err := eventos.Cargar(rutaDataset)
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}
	return Nuevo(repositorio)
}

// TestObtenerEvento revisa el código de estado y el ID devuelto en cada caso
func TestObtenerEvento(t *testing.T) {
	srv := nuevoServicio(t)

	casos := []struct {
		id     string
		codigo codes.Code
	}{
		{id: "EVT-0001", codigo: codes.OK},
		{id: "EVT-1000", codigo: codes.OK},
		{id: "", codigo: codes.InvalidArgument},
		{id: "NO-EXISTE", codigo: codes.NotFound},
		{id: "evt-0001", codigo: codes.NotFound},
		{id: "EVT-1001", codigo: codes.NotFound},
	}

	for _, caso := range casos {
		t.Run(fmt.Sprintf("%q", caso.id), func(t *testing.T) {
			evento, err := srv.ObtenerEvento(context.Background(), &ticketerav1.ObtenerEventoRequest{Id: caso.id})
			if codigo := status.Code(err); codigo != caso.codigo {
				t.Fatalf("se obtuvo el código %s, se esperaba %s", codigo, caso.codigo)
			}
			if caso.codigo == codes.OK && evento.GetId() != caso.id {
				t.Fatalf("se obtuvo el ID %q, se esperaba %q", evento.GetId(), caso.id)
			}
		})
	}
}

// TestListarEventos revisa la cantidad, el orden y los campos del primer evento
func TestListarEventos(t *testing.T) {
	respuesta, err := nuevoServicio(t).ListarEventos(context.Background(), &ticketerav1.ListarEventosRequest{})
	if err != nil {
		t.Fatalf("error inesperado: %v", err)
	}

	lista := respuesta.GetEventos()
	if len(lista) != 50 {
		t.Fatalf("se obtuvieron %d eventos, se esperaban 50", len(lista))
	}

	for posicion, evento := range lista {
		if esperado := fmt.Sprintf("EVT-%04d", posicion+1); evento.GetId() != esperado {
			t.Fatalf("en la posición %d se obtuvo %q, se esperaba %q", posicion, evento.GetId(), esperado)
		}
	}

	esperado := &ticketerav1.Evento{
		Id:          "EVT-0001",
		Nombre:      "Gala de Rock con Lago Atitlan #1",
		Descripcion: "Evento ficticio de rock presentado por Lago Atitlan. Apertura de puertas dos horas antes. Generado para benchmark (id 1).",
		Fecha:       "2027-03-26T19:00:00Z",
		Ubicacion:   "Arena Norte, Ciudad de Guatemala",
	}
	if !proto.Equal(lista[0], esperado) {
		t.Fatalf("se obtuvo %v, se esperaba %v", lista[0], esperado)
	}
}
