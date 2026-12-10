using Grpc.Core;
using Grpc.Health.V1;
using Grpc.Net.Client;
using Microsoft.AspNetCore.Mvc.Testing;
using Ticketera.V1;

namespace Ticketera.Eventos.Tests;

/// <summary>Pruebas de integracion en proceso (TestServer) contra el dataset real data/eventos.json.</summary>
public sealed class ServicioFixture : IDisposable
{
    public WebApplicationFactory<Program> Factory { get; }
    public GrpcChannel Channel { get; }

    public ServicioFixture()
    {
        var dir = AppContext.BaseDirectory;
        while (dir is not null && !File.Exists(Path.Combine(dir, "data", "eventos.json")))
            dir = Path.GetDirectoryName(dir);
        if (dir is null) throw new InvalidOperationException("No se encontro data/eventos.json");
        Environment.SetEnvironmentVariable("EVENTOS_PATH", Path.Combine(dir, "data", "eventos.json"));

        Factory = new WebApplicationFactory<Program>();
        Channel = GrpcChannel.ForAddress(Factory.Server.BaseAddress, new GrpcChannelOptions
        {
            HttpHandler = Factory.Server.CreateHandler(),
        });
    }

    public void Dispose() { Channel.Dispose(); Factory.Dispose(); }
}

public class EventoServiceTests : IClassFixture<ServicioFixture>
{
    private readonly EventoService.EventoServiceClient _client;
    private readonly Health.HealthClient _health;

    public EventoServiceTests(ServicioFixture f)
    {
        _client = new EventoService.EventoServiceClient(f.Channel);
        _health = new Health.HealthClient(f.Channel);
    }

    [Fact]
    public async Task ObtenerEvento_Existente_DevuelveEvento()
    {
        var e = await _client.ObtenerEventoAsync(new ObtenerEventoRequest { Id = "EVT-0001" });
        Assert.Equal("EVT-0001", e.Id);
        Assert.False(string.IsNullOrEmpty(e.Nombre));
        Assert.EndsWith("Z", e.Fecha);
    }

    [Fact]
    public async Task ObtenerEvento_UltimoDelDataset_Existe()
    {
        var e = await _client.ObtenerEventoAsync(new ObtenerEventoRequest { Id = "EVT-1000" });
        Assert.Equal("EVT-1000", e.Id);
    }

    [Fact]
    public async Task ObtenerEvento_IdVacio_InvalidArgument()
    {
        var ex = await Assert.ThrowsAsync<RpcException>(
            async () => await _client.ObtenerEventoAsync(new ObtenerEventoRequest { Id = "" }));
        Assert.Equal(StatusCode.InvalidArgument, ex.StatusCode);
    }

    [Theory]
    [InlineData("NO-EXISTE")]
    [InlineData("evt-0001")]   // sensible a mayusculas
    [InlineData("EVT-1001")]
    public async Task ObtenerEvento_Inexistente_NotFound(string id)
    {
        var ex = await Assert.ThrowsAsync<RpcException>(
            async () => await _client.ObtenerEventoAsync(new ObtenerEventoRequest { Id = id }));
        Assert.Equal(StatusCode.NotFound, ex.StatusCode);
    }

    [Fact]
    public async Task ListarEventos_Devuelve50EnOrdenOriginal()
    {
        var r = await _client.ListarEventosAsync(new ListarEventosRequest());
        Assert.Equal(50, r.Eventos.Count);
        for (var i = 0; i < 50; i++)
            Assert.Equal($"EVT-{i + 1:D4}", r.Eventos[i].Id);
    }

    [Theory]
    [InlineData("")]
    [InlineData("ticketera.v1.EventoService")]
    public async Task Health_Serving_TrasCargarDatos(string servicio)
    {
        var r = await _health.CheckAsync(new HealthCheckRequest { Service = servicio });
        Assert.Equal(HealthCheckResponse.Types.ServingStatus.Serving, r.Status);
    }

    [Fact]
    public async Task Health_ServicioDesconocido_NotFound()
    {
        var ex = await Assert.ThrowsAsync<RpcException>(
            async () => await _health.CheckAsync(new HealthCheckRequest { Service = "otro" }));
        Assert.Equal(StatusCode.NotFound, ex.StatusCode);
    }
}

public class EventoStoreTests
{
    [Fact]
    public void Cargar_ArchivoInexistente_Lanza()
        => Assert.Throws<FileNotFoundException>(() => EventoStore.Cargar("/no/existe.json"));

    [Fact]
    public void Cargar_JsonInvalido_Lanza()
    {
        var f = Path.GetTempFileName();
        File.WriteAllText(f, "{ no es json");
        try { Assert.Throws<InvalidDataException>(() => EventoStore.Cargar(f)); }
        finally { File.Delete(f); }
    }

    [Fact]
    public void Cargar_IdDuplicado_Lanza()
    {
        var f = Path.GetTempFileName();
        var items = Enumerable.Range(0, 60).Select(i =>
            $"{{\"id\":\"{(i == 59 ? "X0" : "X" + i)}\",\"nombre\":\"n\",\"descripcion\":\"d\",\"fecha\":\"2027-01-01T00:00:00Z\",\"ubicacion\":\"u\"}}");
        File.WriteAllText(f, "[" + string.Join(",", items) + "]");
        try { Assert.Throws<InvalidDataException>(() => EventoStore.Cargar(f)); }
        finally { File.Delete(f); }
    }
}
