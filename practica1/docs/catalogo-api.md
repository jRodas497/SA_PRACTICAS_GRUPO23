# Catálogo: contrato HTTP e integración

El equipo eligió HTTP REST/JSON como transporte principal provisional mediante
[ADR-001](adr/ADR-001-transporte-comunicacion.md). El enunciado modificado
menciona HTTP pero conserva Protobuf y gRPC en otros apartados; corresponde
confirmar el transporte con el tutor. Se conservan `proto/catalogo.proto` y el
adaptador gRPC; la política de seguridad descrita aquí corresponde a HTTP.

## Solicitudes y permisos

Las rutas requieren `Authorization: Bearer <access_token>` emitido por Keycloak.
Los roles se leen de `realm_access.roles` después de verificar el token. La matriz
se encuentra en `SeguridadHttp`, no en los métodos de negocio.

| Método y ruta | Función | comprador | organizador | administrador |
|---|---|---|---|---|
| `GET /eventos` | Listar | Sí | Sí | Sí |
| `GET /eventos/{id}` | Obtener | Sí | Sí | Sí |
| `POST /eventos` | Crear | No | Sí | Sí |
| `PATCH /eventos/{id}/cancelar` | Cancelar | No | No | Sí |

El ID es un UUID completo. La respuesta de listado es un objeto con `eventos`,
incluye cancelados y se ordena por fecha e ID. Una lista vacía es válida. La
cancelación conserva el registro y se puede repetir: devuelve el mismo estado
`CANCELADO`. La identidad de Reportes debe tener el permiso de lectura acordado.

### Crear evento

`POST /eventos`, con `Content-Type: application/json`:

```json
{"nombre":"Concierto","descripcion":"Prueba","fecha":"2026-12-05T00:30:00Z","ubicacion":"Guatemala"}
```

El nombre y la ubicación son obligatorios y no pueden estar en blanco. La fecha
es obligatoria, debe tener formato ISO 8601 con zona y estar dentro del rango
admitido. La descripción omitida se guarda vacía. El servicio genera el UUID y
asigna estado `ACTIVO`.

La respuesta es 201 y contiene el evento persistido; `Location` señala
`/eventos/{id}`. La fecha representa un instante y PostgreSQL la conserva con
precisión de microsegundos. Una lista sin eventos se devuelve como
`{"eventos":[]}`.

## Códigos de respuesta

| Código | Caso |
|---|---|
| 200 | Consulta o cancelación exitosa. |
| 201 | Evento creado. |
| 400 | JSON, datos o ID inválidos. |
| 401 | Token ausente o autenticación fallida. |
| 403 | Token válido sin el rol requerido. |
| 404 | UUID válido sin evento correspondiente. |
| 503 | Error de acceso transitorio a almacenamiento. |
| 500 | Error interno o de almacenamiento inesperado. |
| 504 | Plazo agotado antes o durante la consulta a PostgreSQL. |

Los errores de aplicación tienen `codigo` y `mensaje`; por ejemplo:
`{"codigo":"INVALID_ARGUMENT","mensaje":"Datos de entrada invalidos"}`.
Spring Security maneja las respuestas de autenticación y autorización, cuyo
cuerpo no debe asumirse idéntico. No se envía SQL ni stack traces al cliente.
El uso de 504 para plazo de Catálogo queda pendiente de acuerdo con el tutor.

## Plazos y JWKS

`CATALOGO_TIMEOUT_MAX_MS` define el máximo del servidor, 3000 ms por defecto.
El cliente puede acortarlo con `X-Timeout-Ms`; un valor ausente o inválido usa
el máximo. El tiempo restante se aplica a las sentencias PostgreSQL como
`statement_timeout`, de modo que la base puede cancelarlas.

`JWKS_TIMEOUT_MS` limita por separado la conexión y la lectura al consultar
llaves públicas, con 500 ms por defecto. Al iniciar la consulta se usa el menor
entre ese límite y el tiempo restante disponible. Esos límites no garantizan una
duración total exacta de toda la petición: las fases pueden acumularse y DNS u
otro trabajo pueden tardar más. Si un commit ocurrió antes de perderse la
respuesta, el cliente no debe asumir que la escritura fue revertida.

## Variables de integración

| Variable | Uso |
|---|---|
| `CATALOGO_HTTP_ENABLED` | Habilita las rutas HTTP; Compose grupal usa `true`. |
| `CATALOGO_HTTP_ADDRESS` / `CATALOGO_HTTP_PORT` | Dirección y puerto; Compose usa `0.0.0.0` en el contenedor y publica 18081 por defecto. |
| `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASSWORD` | Conexión a PostgreSQL. |
| `KEYCLOAK_ISSUER` | Emisor exacto que debe coincidir con `iss`. |
| `KEYCLOAK_JWKS_URL` | URL confiable para consultar llaves públicas del mismo realm. |
| `CATALOGO_AUDIENCE` | Audiencia requerida en `aud`. |
| `JWKS_TIMEOUT_MS` / `CATALOGO_TIMEOUT_MAX_MS` | Límites de consulta JWKS y de petición. |

El realm y Compose grupales usan audiencia `ticketera-catalogo`. El entorno
independiente `catalogo/dev` usa `catalogo`. La URL interna de JWKS puede ser
diferente del issuer público, pero ambas deben corresponder al mismo realm. No
versionar contraseñas, secretos ni tokens activos.

## Evidencia y pendientes

[catalogo/README.md](../catalogo/README.md) describe el arranque y las pruebas
registradas con PostgreSQL, JWT de Keycloak, rotación de llaves y plazos. Se
probó Catálogo con Keycloak y PostgreSQL en Compose; otra prueba temporal con
Reportes generó un resumen a partir de un evento insertado en la base y reutilizó
el token en dos llamadas. Esa evidencia no cubre creación HTTP del evento ni
renovación del token al vencer. La colección Postman y la integración final deben
coordinarse con el equipo. No habilitar gRPC para la entrega sin revisar primero
su seguridad y los requisitos confirmados por el tutor.
