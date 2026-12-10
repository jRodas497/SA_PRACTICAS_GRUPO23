# Contrato comun y reglas de equivalencia (T07)

Estado: **propuesta de Isaac Mahanaim Loarca Bautista, pendiente de acuerdo del equipo** antes de congelar `proto/evento.proto`.
No es un requisito adicional del tutor.

| Elemento | Valor |
|---|---|
| Archivo | `proto/evento.proto` (unico, compartido por las 4 implementaciones) |
| Paquete / servicio | `ticketera.v1` / `EventoService` |
| RPC 1 | `/ticketera.v1.EventoService/ObtenerEvento`: `ObtenerEventoRequest{id}` -> `Evento` |
| RPC 2 | `/ticketera.v1.EventoService/ListarEventos`: `ListarEventosRequest{}` -> `ListarEventosResponse{eventos[]}` |
| Puerto gRPC | `50051`, HTTP/2 sin TLS (solo red local aislada de Compose) |
| Salud | `grpc.health.v1.Health/Check`; servicio `""` (global) y `ticketera.v1.EventoService`; otro nombre -> `NOT_FOUND` |
| Dataset | `data/eventos.json` (1000 eventos), SHA-256 en `data/eventos.json.sha256` |
| Config | `GRPC_PORT` (50051), `EVENTOS_PATH` (`/data/eventos.json`) |

`Evento`: `id` (string), `nombre`, `descripcion`, `fecha` (ISO 8601 UTC `yyyy-MM-ddTHH:mm:ssZ`), `ubicacion` (todos string).

## Comportamiento comun

- `ObtenerEvento`: `id` vacio -> `INVALID_ARGUMENT`; no existe -> `NOT_FOUND`; existe -> `OK`. Busqueda exacta, sensible a mayusculas, sin recortar espacios.
- `ListarEventos`: siempre los **primeros 50** del dataset en el orden original del JSON (`EVT-0001` ... `EVT-0050`).
- Al arrancar: cargar y validar el JSON (>= 50 eventos, IDs unicos y no vacios, campos presentes, fecha ISO 8601 UTC). Si es invalido: registrar el error y terminar con codigo != 0. Salud `NOT_SERVING` hasta que el servidor escuche con los datos cargados; despues `SERVING`.
- Estructura de acceso: indice en memoria por ID + coleccion ordenada. Sin caches de respuestas serializadas, sin retrasos artificiales, sin log por solicitud.

## Casos de equivalencia (las 4 implementaciones deben coincidir)

| # | Entrada | Resultado esperado |
|---|---|---|
| 1 | `ObtenerEvento{id:"EVT-0001"}` | `OK`, `id=EVT-0001` |
| 2 | `ObtenerEvento{id:"EVT-1000"}` | `OK` (ultimo del dataset) |
| 3 | `ObtenerEvento{id:""}` | `INVALID_ARGUMENT` |
| 4 | `ObtenerEvento{id:"NO-EXISTE"}` | `NOT_FOUND` |
| 5 | `ObtenerEvento{id:"evt-0001"}` | `NOT_FOUND` |
| 6 | `ObtenerEvento{id:"EVT-1001"}` | `NOT_FOUND` |
| 7 | `ListarEventos{}` | `OK`, 50 elementos, ids `EVT-0001..EVT-0050` en orden |
| 8 | `Health/Check{service:""}` y `{service:"ticketera.v1.EventoService"}` | `SERVING` tras cargar |
| 9 | `Health/Check{service:"otro"}` | `NOT_FOUND` |
| 10 | Dataset inexistente/invalido | error en log, proceso termina != 0 |

Las pruebas del servicio .NET (`services/dotnet/tests`) cubren estos casos; Jorge Manuel Atz Muñoz y Juan José Rodas Mansilla pueden reutilizar la tabla.

## Ejemplos (ghz o grpcurl con `-proto proto/evento.proto`)

```
ObtenerEvento  {"id":"EVT-0042"}  -> {"id":"EVT-0042","nombre":"...","descripcion":"...","fecha":"2027-..Z","ubicacion":"..."}
ListarEventos  {}                 -> {"eventos":[ {EVT-0001}, ..., {EVT-0050} ]}
```

## Dataset

`python3 data/generar_eventos.py` (semilla 20261204) regenera el JSON byte a byte; ids `EVT-0001..EVT-1000`; datos ficticios.
`proto/health.proto` es copia del proto estandar `grpc.health.v1`, usada solo por la sonda externa.
