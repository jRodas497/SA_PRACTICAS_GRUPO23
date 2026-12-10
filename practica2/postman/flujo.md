# Flujo y salidas esperadas

Complemento de [README.md](README.md): qué responde cada petición de la colección, en qué orden
conviene ejecutarlas y qué revisar cuando algo falla.

El orden de la colección sigue un flujo de uso: comprobar que el servicio está vivo, ver qué eventos
hay, consultar uno y probar las validaciones. Las salidas de abajo son de `VER=1 postman/flujo.sh`
contra Java; las cuatro implementaciones devolvieron las mismas respuestas y los mismos códigos
(10 de 10 en cada una). En Postman se ve el mismo JSON y el código en la línea de estado.

**01-02. ¿Está vivo?** Según el contrato, mientras carga los datos la salud responde `NOT_SERVING`
(o la conexión todavía falla); cuando terminó:

```json
{ "status": "SERVING" }
```

**04. ¿Qué eventos hay?** `ListarEventos` devuelve siempre los primeros 50 del dataset, en orden:

```json
{
  "eventos": [
    {
      "id": "EVT-0001",
      "nombre": "Gala de Rock con Lago Atitlan #1",
      "descripcion": "Evento ficticio de rock presentado por Lago Atitlan. Apertura de puertas dos horas antes. Generado para benchmark (id 1).",
      "fecha": "2027-03-26T19:00:00Z",
      "ubicacion": "Arena Norte, Ciudad de Guatemala"
    },
    "... 48 eventos más ...",
    { "id": "EVT-0050", "...": "..." }
  ]
}
```

**05-06. Detalle de un evento.** `ObtenerEvento` con un id del listado (o cualquiera hasta `EVT-1000`):

```json
{
  "id": "EVT-0001",
  "nombre": "Gala de Rock con Lago Atitlan #1",
  "descripcion": "Evento ficticio de rock presentado por Lago Atitlan. Apertura de puertas dos horas antes. Generado para benchmark (id 1).",
  "fecha": "2027-03-26T19:00:00Z",
  "ubicacion": "Arena Norte, Ciudad de Guatemala"
}
```

**03 y 07-10. Validaciones.** No hay cuerpo de respuesta, solo el código y un mensaje. El contrato
fija el código; el texto depende de la implementación:

| # | Código | Go | Rust | .NET | Java |
|---|---|---|---|---|---|
| 03 | `NOT_FOUND` | `unknown service` | `service not registered` | (vacío) | `unknown service otro` |
| 07 | `INVALID_ARGUMENT` | `el id es obligatorio` | `el id es obligatorio` | `id es requerido` | `el id es obligatorio` |
| 08-10 | `NOT_FOUND` | `no existe un evento con el id "<id>"` | igual que Go | `evento no encontrado` | igual que Go |

La búsqueda es exacta: `evt-0001` no encuentra `EVT-0001` y no se recortan espacios.

Salida resumida de `postman/flujo.sh` (sin `VER=1`):

```text
Flujo de la colección contra localhost:50051 (proto en .../proto)
  PASA  01 Salud global                       OK                status: SERVING
  PASA  02 Salud de EventoService             OK                status: SERVING
  PASA  03 Salud de servicio desconocido      NOT_FOUND         mensaje: unknown service otro
  PASA  04 Listar eventos                     OK                50 eventos: EVT-0001 ... EVT-0050
  PASA  05 Obtener EVT-0001                   OK                EVT-0001 | Gala de Rock con Lago Atitlan #1 | 2027-03-26T19:00:00Z
  PASA  06 Obtener EVT-1000 (último)          OK                EVT-1000 | Encuentro de Rock con Sol de Antigua #1000 | 2028-06-16T23:00:00Z
  PASA  07 Obtener con id vacío               INVALID_ARGUMENT  mensaje: el id es obligatorio
  PASA  08 Obtener NO-EXISTE                  NOT_FOUND         mensaje: no existe un evento con el id "NO-EXISTE"
  PASA  09 Obtener evt-0001 (minúsculas)      NOT_FOUND         mensaje: no existe un evento con el id "evt-0001"
  PASA  10 Obtener EVT-1001 (fuera de rango)  NOT_FOUND         mensaje: no existe un evento con el id "EVT-1001"
10 de 10 casos correctos
```

`flujo.sh` termina con 0 si todo pasa, 1 si algún caso falla (muestra `FALLA` y el motivo), 2 si
falta `grpcurl` o `jq`, y 3 si el servicio no responde `SERVING` a tiempo. Con `VER=1` imprime antes
de cada caso el comando `grpcurl` equivalente, listo para copiar, y la respuesta completa.

## Problemas comunes

| Síntoma | Causa y solución |
|---|---|
| `Failed to dial target host` / `connection refused` | No hay servicio en ese puerto o sigue arrancando. `docker ps`, `docker logs ticketera-<lenguaje>`; Java tarda unos segundos |
| *Select a method* vacío en Postman | Falta la definición: el servicio no tiene reflection. Importa el `.proto` (sección 2, paso 3) |
| Error de TLS o *handshake* en Postman | El candado de TLS está encendido; apágalo |
| `{{servidor}}` no se resuelve | No está seleccionado el entorno **Ticketera P2 local** |
| `Bind for 0.0.0.0:50051 failed: port is already allocated` | Ya hay otro servicio de la práctica arriba. `docker compose --profile <lenguaje> down` del anterior, o usa otro puerto (1.2) |
| `UNAVAILABLE` o `NOT_SERVING` justo después del `up` | El servicio todavía carga los datos; espera a `SERVING` |
| El contenedor termina solo | Dataset ausente o inválido: el servicio registra el error y sale con código distinto de 0 (`docker logs`) |
| La versión web de Postman no llama al servicio | Usa Postman de escritorio o el Desktop Agent |
