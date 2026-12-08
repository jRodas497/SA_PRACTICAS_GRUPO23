using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using Ticketera.V1;

namespace Ticketera.Eventos;

/// <summary>Almacenamiento en memoria: indice por ID + coleccion ordenada (orden original del JSON).</summary>
public sealed class EventoStore
{
    public const int TamanoListado = 50;

    private readonly Dictionary<string, Evento> _porId;
    private readonly Evento[] _ordenados;

    private EventoStore(Evento[] ordenados, Dictionary<string, Evento> porId)
    {
        _ordenados = ordenados;
        _porId = porId;
    }

    public int Count => _ordenados.Length;

    public bool TryGet(string id, out Evento? evento) => _porId.TryGetValue(id, out evento);

    /// <summary>Primeros 50 eventos en su orden original.</summary>
    public ReadOnlySpan<Evento> Primeros() => _ordenados.AsSpan(0, TamanoListado);

    private sealed record EventoDto(
        [property: JsonPropertyName("id")] string? Id,
        [property: JsonPropertyName("nombre")] string? Nombre,
        [property: JsonPropertyName("descripcion")] string? Descripcion,
        [property: JsonPropertyName("fecha")] string? Fecha,
        [property: JsonPropertyName("ubicacion")] string? Ubicacion);

    /// <summary>Carga y valida el JSON. Lanza InvalidDataException si el dataset es invalido.</summary>
    public static EventoStore Cargar(string ruta)
    {
        if (!File.Exists(ruta))
            throw new FileNotFoundException($"Dataset no encontrado: {ruta}");

        using var stream = File.OpenRead(ruta);
        EventoDto[]? dtos;
        try
        {
            dtos = JsonSerializer.Deserialize<EventoDto[]>(stream);
        }
        catch (JsonException ex)
        {
            throw new InvalidDataException($"JSON invalido en {ruta}: {ex.Message}", ex);
        }
        if (dtos is null || dtos.Length < TamanoListado)
            throw new InvalidDataException($"El dataset debe contener al menos {TamanoListado} eventos.");

        var lista = new Evento[dtos.Length];
        var indice = new Dictionary<string, Evento>(dtos.Length, StringComparer.Ordinal);
        for (var i = 0; i < dtos.Length; i++)
        {
            var d = dtos[i];
            if (string.IsNullOrEmpty(d.Id) || d.Nombre is null || d.Descripcion is null
                || d.Fecha is null || d.Ubicacion is null)
                throw new InvalidDataException($"Evento #{i} con campos faltantes o ID vacio.");
            if (!DateTimeOffset.TryParseExact(d.Fecha, "yyyy-MM-dd'T'HH:mm:ss'Z'",
                    CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out _))
                throw new InvalidDataException($"Evento {d.Id}: fecha invalida '{d.Fecha}'.");

            var ev = new Evento
            {
                Id = d.Id, Nombre = d.Nombre, Descripcion = d.Descripcion,
                Fecha = d.Fecha, Ubicacion = d.Ubicacion,
            };
            if (!indice.TryAdd(d.Id, ev))
                throw new InvalidDataException($"ID duplicado: {d.Id}");
            lista[i] = ev;
        }
        return new EventoStore(lista, indice);
    }
}
