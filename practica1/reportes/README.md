# Servicio de Reportes

Servicio en Go que se identifica ante Keycloak con **Client Credentials** y consulta `ListarEventos` del Servicio de Catálogo (`GET /eventos`) para armar un resumen de eventos por fecha.

## Endpoints

| Método | Ruta | Descripción |
|---|---|---|
| GET | `/health` | Indica si el proceso está arriba. No consulta Keycloak ni Catálogo |
| GET | `/reportes/eventos-por-fecha` | Resumen de eventos agrupados por fecha en la zona configurada |

El endpoint del reporte no pide autenticación de entrada. Por eso en Compose se publica solo en `127.0.0.1`.

Respuesta exitosa:

```json
{
  "zonaHoraria": "America/Guatemala",
  "generadoEn": "2026-12-04T14:00:00-06:00",
  "totalEventos": 2,
  "resumen": [
    {"fecha": "2026-12-04", "totalEventos": 1, "activos": 1, "cancelados": 0},
    {"fecha": "2026-12-06", "totalEventos": 1, "activos": 0, "cancelados": 1}
  ]
}
```

El header `X-Solicitudes-Token` dice cuántas veces ha pedido token a Keycloak desde que arrancó el servicio. Si se llama varias veces dentro de los 5 minutos y el número no sube, el token se está reutilizando.

## Errores

Formato: `{"codigo","mensaje","origen","statusOrigen"}`.

| Status | Código | Origen | Causa típica |
|---|---|---|---|
| 502 | `TOKEN_SERVICIO_RECHAZADO` | keycloak | Secret incorrecto (`invalid_client`) o cliente sin service account (`unauthorized_client`) |
| 503 | `IDENTIDAD_NO_DISPONIBLE` | keycloak | Keycloak apagado o URL mala |
| 502 | `CATALOGO_UNAUTHENTICATED` | catalogo | Token sin audiencia `catalogo`, issuer distinto o firma no verificable (persiste después de reintentar con token nuevo) |
| 502 | `CATALOGO_PERMISSION_DENIED` | catalogo | La cuenta de servicio no tiene rol `comprador`, `organizador` ni `administrador` |
| 504 | `DEADLINE_EXCEEDED` | catalogo o keycloak | Se agotó el plazo o el timeout |
| 503 | `CATALOGO_NO_DISPONIBLE` | catalogo | Catálogo apagado o su base de datos no disponible |
| 502 | `RESPUESTA_INVALIDA` | catalogo | Respuesta que no cumple el contrato (fecha o estado inválidos) |

## Variables de entorno

| Variable | Obligatoria | Por defecto |
|---|---|---|
| `KEYCLOAK_TOKEN_URL` | sí | — |
| `REPORTES_CLIENT_ID` | sí | — |
| `REPORTES_CLIENT_SECRET` | sí | — |
| `CATALOGO_BASE_URL` | sí | — |
| `REPORTES_HTTP_ADDRESS` | no | `127.0.0.1` (en la imagen: `0.0.0.0`) |
| `REPORTES_HTTP_PORT` | no | `18082` |
| `KEYCLOAK_TIMEOUT_MS` | no | `5000` |
| `HTTP_TIMEOUT_MS` | no | `10000` |
| `CATALOGO_PLAZO_MS` | no | `3000` (se envía en `X-Timeout-Ms`) |
| `TOKEN_REFRESH_MARGIN_SECONDS` | no | `30` |
| `REPORTES_ZONA_HORARIA` | no | `America/Guatemala` |
| `REPORTES_LOG_LEVEL` | no | `info` |

## Ejecución local

```bash
cd reportes
go test -race ./...
KEYCLOAK_TOKEN_URL=http://localhost:18080/realms/ticketera/protocol/openid-connect/token \
REPORTES_CLIENT_ID=ticketera-reportes \
REPORTES_CLIENT_SECRET=<secret local> \
CATALOGO_BASE_URL=http://localhost:18081 \
go run ./cmd/reportes
curl -i http://127.0.0.1:18082/reportes/eventos-por-fecha
```

## Docker

```bash
docker build -t ticketera-reportes ./reportes
```

La imagen usa `distroless/static` con usuario sin privilegios. El healthcheck lo hace el mismo binario con `/reportes -healthcheck`.

Ejemplo del servicio en `docker-compose.yml`, con los nombres a ajustar a los del Compose raíz:

```yaml
  reportes:
    build: ./reportes
    restart: unless-stopped
    environment:
      KEYCLOAK_TOKEN_URL: http://keycloak:8080/realms/ticketera/protocol/openid-connect/token
      REPORTES_CLIENT_ID: ${REPORTES_CLIENT_ID:-ticketera-reportes}
      REPORTES_CLIENT_SECRET: ${REPORTES_CLIENT_SECRET:?Define REPORTES_CLIENT_SECRET en .env}
      CATALOGO_BASE_URL: http://catalogo:18081
    ports:
      - "127.0.0.1:18082:18082"
    depends_on:
      keycloak:
        condition: service_started
```

No depende del healthcheck de Catálogo para arrancar. Pide el token y consulta Catálogo solo cuando llega una petición al reporte, y si alguno no está listo responde un error claro.
