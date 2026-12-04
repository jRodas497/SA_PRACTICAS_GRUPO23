# Catálogo: contrato e integración pendientes de confirmar

El equipo adopta HTTP REST/JSON como transporte principal según
[ADR-001](adr/ADR-001-transporte-comunicacion.md), aceptado provisionalmente y
pendiente de confirmación del tutor. Se conserva `proto/catalogo.proto` y el
adaptador gRPC existente, sin continuar dos implementaciones completas en paralelo.

## Contrato Protobuf conservado

Servicio: `ticketera.catalogo.v1.ServicioCatalogo`. Mensajes y campos definitivos
del avance actual: `proto/catalogo.proto`. La lista incluye eventos cancelados,
ordenados por fecha e ID. Cancelar es idempotente y no borra el registro.

Las operaciones comparten `CatalogoService`, independiente del transporte.
El adaptador gRPC convierte mensajes y errores; `EventoRepository` ejecuta SQL.
Los adaptadores permanecen desactivados por defecto hasta integrar JWT.

## Contrato HTTP implementado (activación local explícita)

| Operación | Ruta | Éxito |
|---|---|---|
| ListarEventos | `GET /eventos` | 200, objeto con `eventos` |
| ObtenerEvento | `GET /eventos/{id}` | 200, evento |
| CrearEvento | `POST /eventos` | 201, evento |
| CancelarEvento | `PATCH /eventos/{id}/cancelar` | 200, evento |

Modelo JSON: `id`, `nombre`, `descripcion`, `fecha` ISO 8601 con zona,
`ubicacion`, `estado` (`ACTIVO` o `CANCELADO`). Errores propuestos: 400 por entrada
inválida, 404 por evento inexistente, 401 por autenticación fallida, 403 por
permiso insuficiente, 503 por indisponibilidad transitoria y 500 por fallo interno.
400, 404, 500 y 503 están implementados. 401/403 corresponden al siguiente
bloque de autenticación/autorización; todavía no se comprueban tokens.

## Acuerdos que afectan la integración

- Revisar ADR-001 cuando el tutor confirme el transporte y formato obligatorios.
  El equipo trabaja provisionalmente con REST/JSON.
- Confirmar audiencia con integrante 1: el realm de desarrollo existente utiliza
  `catalogo`; `ticketera-catalogo` en la guía es una propuesta. No cambiar solo
  un extremo de esta configuración.
- Confirmar issuer canónico y JWKS accesible desde Docker sin desactivar `iss`.
- Confirmar identidad de Reportes y permiso de lectura; no otorgar administración.
- Las variables DB actuales equivalen a la configuración externa de persistencia
  solicitada; no es necesario sustituirlas por `DATABASE_URL`.
- JWT/JWKS, RBAC centralizado, timeouts, Dockerfile, Postman y validación dentro
  de Compose siguen pendientes. Las pruebas actuales no acreditan esos bloques.

La documentación de ejecución y pruebas está en `catalogo/README.md`. La matriz
requerida sigue siendo: lectura para comprador/organizador/administrador;
creación para organizador/administrador; cancelación solo para administrador.

## Ejemplo de creación

`POST /eventos`, `Content-Type: application/json`:

```json
{"nombre":"Concierto","descripcion":"Prueba","fecha":"2026-12-05T00:30:00Z","ubicacion":"Guatemala"}
```

Devuelve 201 con el evento persistido y encabezado `Location: /eventos/{id}`.
El ID y estado los asigna la aplicación; la descripción omitida se guarda vacía.
La fecha exige ISO 8601 con zona, se representa en UTC y se persiste con precisión
de microsegundos. El listado devuelve `{ "eventos": [] }` si no hay registros.
Cancelación repetida devuelve 200 con el mismo evento cancelado.
Errores del adaptador: `{ "codigo": "INVALID_ARGUMENT", "mensaje": "Datos de entrada invalidos" }`.
La autenticación futura usará `Authorization: Bearer <access_token>`.

## Puerto y activación de desarrollo

`CATALOGO_HTTP_PORT` tiene valor predeterminado 18081, separado de Keycloak 18080.
`CATALOGO_HTTP_ADDRESS` tiene valor predeterminado `127.0.0.1`; para el futuro
contenedor deberá configurarse `0.0.0.0` por el integrante 1.
Los endpoints se activan únicamente con `CATALOGO_HTTP_ENABLED=true` mientras se
implementa JWT. Esa activación temporal permite llamadas sin token, solo para
pruebas locales; no acredita los requisitos de seguridad. gRPC sigue desactivado
por defecto mediante su bandera independiente.
No se ha definido aún el presupuesto de trabajo y cancelación HTTP; no se
promete que un timeout del cliente detenga el trabajo del servidor.
