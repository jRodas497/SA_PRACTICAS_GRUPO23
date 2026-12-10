using Grpc.Core;
using Ticketera.V1;

namespace Ticketera.Eventos;

/// <summary>Logica del servicio. Sin logs por solicitud, sin caches de respuestas, sin retrasos.</summary>
public sealed class EventoServiceImpl : EventoService.EventoServiceBase
{
    private readonly EventoStore _store;

    public EventoServiceImpl(EventoStore store) => _store = store;

    public override Task<Evento> ObtenerEvento(ObtenerEventoRequest request, ServerCallContext context)
    {
        if (string.IsNullOrEmpty(request.Id))
            throw new RpcException(new Status(StatusCode.InvalidArgument, "id es requerido"));
        if (!_store.TryGet(request.Id, out var evento))
            throw new RpcException(new Status(StatusCode.NotFound, "evento no encontrado"));
        return Task.FromResult(evento!);
    }

    public override Task<ListarEventosResponse> ListarEventos(ListarEventosRequest request, ServerCallContext context)
    {
        var respuesta = new ListarEventosResponse();
        foreach (var e in _store.Primeros())
            respuesta.Eventos.Add(e);
        return Task.FromResult(respuesta);
    }
}
