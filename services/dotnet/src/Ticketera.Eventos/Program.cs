using Grpc.Health.V1;
using Grpc.HealthCheck;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Ticketera.Eventos;

// Configuracion por variables de entorno (mismos nombres que en las otras implementaciones):
//   GRPC_PORT     puerto gRPC (por defecto 50051)
//   EVENTOS_PATH  ruta del dataset JSON (por defecto /data/eventos.json)
var port = int.TryParse(Environment.GetEnvironmentVariable("GRPC_PORT"), out var p) ? p : 50051;
var ruta = Environment.GetEnvironmentVariable("EVENTOS_PATH") ?? "/data/eventos.json";

var builder = WebApplication.CreateBuilder(args);
builder.Logging.SetMinimumLevel(LogLevel.Warning);
builder.Logging.AddFilter("Program", LogLevel.Information);

EventoStore store;
try
{
    store = EventoStore.Cargar(ruta);
}
catch (Exception ex)
{
    Console.Error.WriteLine($"[FATAL] No se pudo cargar el dataset '{ruta}': {ex.Message}");
    return 1;
}

var health = new HealthServiceImpl();
// Estado NOT_SERVING hasta que el servidor este escuchando (ver ApplicationStarted).
health.SetStatus("", HealthCheckResponse.Types.ServingStatus.NotServing);
health.SetStatus("ticketera.v1.EventoService", HealthCheckResponse.Types.ServingStatus.NotServing);

builder.WebHost.ConfigureKestrel(o =>
    o.ListenAnyIP(port, l => l.Protocols = HttpProtocols.Http2)); // gRPC sin TLS, solo red local aislada

builder.Services.AddGrpc();
builder.Services.AddSingleton(store);
builder.Services.AddSingleton(health);

var app = builder.Build();
app.MapGrpcService<EventoServiceImpl>();
app.MapGrpcService<HealthServiceImpl>();

app.Lifetime.ApplicationStarted.Register(() =>
{
    health.SetStatus("", HealthCheckResponse.Types.ServingStatus.Serving);
    health.SetStatus("ticketera.v1.EventoService", HealthCheckResponse.Types.ServingStatus.Serving);
    app.Logger.LogInformation("SERVING: {Count} eventos cargados desde {Ruta}, puerto {Port}", store.Count, ruta, port);
});

app.Run();
return 0;

public partial class Program;
