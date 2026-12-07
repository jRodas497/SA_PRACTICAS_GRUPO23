// servicio implementa los métodos gRPC de consulta de eventos
package servicio

import (
	"context"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"ticketera/eventos/gen/ticketerav1"
	"ticketera/eventos/internal/eventos"
)

// Servicio atiende las consultas usando el repositorio en memoria
type Servicio struct {
	ticketerav1.UnimplementedEventoServiceServer
	repositorio *eventos.Repositorio
}

// Nuevo crea el servicio a partir de un repositorio ya cargado
func Nuevo(repositorio *eventos.Repositorio) *Servicio {
	return &Servicio{repositorio: repositorio}
}

// ObtenerEvento devuelve el evento con el ID solicitado
func (s *Servicio) ObtenerEvento(_ context.Context, solicitud *ticketerav1.ObtenerEventoRequest) (*ticketerav1.Evento, error) {
	id := solicitud.GetId()
	if id == "" {
		return nil, status.Error(codes.InvalidArgument, "el id es obligatorio")
	}

	evento, existe := s.repositorio.Obtener(id)
	if !existe {
		return nil, status.Errorf(codes.NotFound, "no existe un evento con el id %q", id)
	}

	return aMensaje(evento), nil
}

// ListarEventos devuelve los primeros eventos en su orden original
func (s *Servicio) ListarEventos(_ context.Context, _ *ticketerav1.ListarEventosRequest) (*ticketerav1.ListarEventosResponse, error) {
	primeros := s.repositorio.Primeros()

	mensajes := make([]*ticketerav1.Evento, len(primeros))
	for posicion, evento := range primeros {
		mensajes[posicion] = aMensaje(evento)
	}

	return &ticketerav1.ListarEventosResponse{Eventos: mensajes}, nil
}

// aMensaje construye un mensaje protobuf nuevo a partir de un evento
func aMensaje(evento eventos.Evento) *ticketerav1.Evento {
	return &ticketerav1.Evento{
		Id:          evento.ID,
		Nombre:      evento.Nombre,
		Descripcion: evento.Descripcion,
		Fecha:       evento.Fecha,
		Ubicacion:   evento.Ubicacion,
	}
}
