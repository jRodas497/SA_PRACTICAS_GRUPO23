# Documento técnico - Práctica 1: identidad y comunicación entre servicios

## Índice

1. [Introducción](#1-introducción)
2. [Arquitectura general](#2-arquitectura-general)
3. [Identidad con Keycloak](#3-identidad-con-keycloak)
4. [Flujo Authorization Code con PKCE](#4-flujo-authorization-code-con-pkce)
5. [Flujo Client Credentials entre Reportes y Catálogo](#5-flujo-client-credentials-entre-reportes-y-catálogo)
6. [Validación del JWT en Catálogo](#6-validación-del-jwt-en-catálogo)
7. [Matriz de permisos por rol y método](#7-matriz-de-permisos-por-rol-y-método)
8. [Servicio de Reportes](#8-servicio-de-reportes)
9. [Matriz de decisiones técnicas](#9-matriz-de-decisiones-técnicas)
10. [Pruebas](#10-pruebas)
11. [Diagnóstico de fallas](#11-diagnóstico-de-fallas)
12. [Conclusiones](#12-conclusiones)

## 1. Introducción

En esta práctica se armó la base de identidad de la ticketera. Keycloak es el único que emite tokens: ningún servicio guarda contraseñas ni tiene un login propio. Sobre esa base hay dos servicios:

- **Catálogo** (Spring Boot): guarda los eventos en PostgreSQL y valida el JWT en cada petición.
- **Reportes** (Go): un servicio sin usuario, que se identifica con su propia cuenta de servicio y consume a Catálogo.

Todo se levanta con `docker compose up` y el realm ya importado. Los secretos van en un `.env` que no se sube al repositorio.

El documento explica cómo se conectan las piezas, los dos flujos de OAuth 2.0 que se usan, cómo se valida el token, quién puede hacer qué, por qué se tomaron ciertas decisiones y cómo se diagnostican las fallas típicas.

## 2. Arquitectura general

| Componente | Tecnología | Puerto publicado | Qué hace |
|---|---|---|---|
| PostgreSQL | postgres 17 | ninguno | Base `catalogo` para los eventos y base `keycloak` para Keycloak |
| Keycloak | 26.8.2 | `127.0.0.1:18080` | Proveedor de identidad: realm `ticketera`, emite y firma los tokens |
| Catálogo | Spring Boot | `127.0.0.1:18081` | API de eventos, valida el JWT y aplica la matriz de permisos |
| Reportes | Go 1.24 | `127.0.0.1:18082` | Pide su token con Client Credentials y arma un resumen de eventos por fecha |
| Frontend (opcional) | React + oidc-client-ts | `127.0.0.1:3000` | Demostración del login con PKCE |

Todos los contenedores están en la red interna `ticketera_interna`. Entre ellos se hablan por nombre de servicio (`keycloak:8080`, `catalogo:18081`). Los puertos se publican solo en `127.0.0.1`, para que no queden abiertos hacia la red de la máquina.

Comandos:

```bash
./scripts/init-env.sh     # crea el .env con secretos locales aleatorios
docker compose up -d      # levanta todo con el realm importado
docker compose ps         # todos deberían quedar healthy
```

## 3. Identidad con Keycloak

El realm `ticketera` se importa desde `infra/keycloak/ticketera-realm.json` al arrancar. El detalle completo está en [identidad.md](identidad.md); acá va lo principal:

- **Roles:** `comprador`, `organizador` y `administrador`. Hay un usuario de prueba por rol: `comprador1`, `organizador1` y `admin1`.
- **Cliente `ticketera-web`:** público, sin secret. Solo permite Authorization Code con PKCE S256 obligatorio. No permite password grant ni implicit.
- **Cliente `ticketera-reportes`:** confidencial. Solo permite Client Credentials. Su cuenta de servicio tiene únicamente el rol `comprador`, que alcanza para leer y para nada más.
- **Tokens:** el access token dura 5 minutos (300 s). Los dos clientes tienen un mapper de audiencia, así que el token lleva `aud = ticketera-catalogo`.
- **Issuer fijo:** Keycloak tiene `KC_HOSTNAME=http://localhost:18080`. Así el `iss` siempre es `http://localhost:18080/realms/ticketera`, aunque el token se pida desde adentro de Docker por `http://keycloak:8080`. Si no se fijara, el issuer cambiaría según desde dónde se pide el token y Catálogo lo rechazaría.
- **Sin secretos en el JSON:** la contraseña de los usuarios y el secret de Reportes aparecen como `${DEV_USER_PASSWORD}` y `${REPORTES_CLIENT_SECRET}`. Keycloak los reemplaza con las variables de entorno al importar el realm.

## 4. Flujo Authorization Code con PKCE

Fuente: [diagrams/autorizacion-pkce.mmd](diagrams/autorizacion-pkce.mmd)

![Flujo Authorization Code con PKCE](diagrams/autorizacion-pkce.png)

Es el flujo de los usuarios. Como el frontend corre en el navegador, no puede guardar un secret, y por eso se usa PKCE:

1. El frontend genera un `code_verifier` aleatorio y manda a Keycloak solo su hash (`code_challenge`, con S256), junto con un `state`.
2. El usuario se autentica en la pantalla de Keycloak, no en el frontend. Por eso no hay login propio.
3. Keycloak devuelve un código de autorización. El frontend revisa que el `state` sea el mismo que mandó, para evitar que le inyecten un código de otra sesión.
4. El frontend cambia el código por los tokens, mandando el `code_verifier` original. Keycloak calcula el hash y lo compara con el `code_challenge` que guardó. Si alguien se robó el código en el redirect, no le sirve, porque no tiene el verifier.
5. Con el access token llama a Catálogo. Treinta segundos antes de que venza, lo renueva con el refresh token.
6. Al cerrar sesión, Keycloak termina la sesión y el refresh token deja de funcionar.

## 5. Flujo Client Credentials entre Reportes y Catálogo

Fuente: [diagrams/credenciales-cliente-reportes.mmd](diagrams/credenciales-cliente-reportes.mmd)

![Flujo Client Credentials](diagrams/credenciales-cliente-reportes.png)

Acá no hay usuario. Reportes se identifica a sí mismo con su `client_id` y `client_secret`:

1. Cuando llega una petición al reporte, Reportes revisa si tiene un token guardado en memoria. Si no tiene, o le quedan menos de 30 s, lo pide a Keycloak con `grant_type=client_credentials`.
2. Si el token sigue vigente, lo reutiliza. Así no se pide un token nuevo en cada llamada, que es lo que pide el enunciado.
3. Llama a `GET /eventos` de Catálogo con el Bearer y con `X-Timeout-Ms`, para que Catálogo sepa cuánto tiempo tiene para responder.
4. Catálogo valida el token (sección 6). Si responde 401, Reportes descarta el token, pide uno nuevo y reintenta **una sola vez**. Un 403 no se reintenta, porque un token nuevo traería los mismos roles.
5. Con la lista de eventos, Reportes convierte las fechas a la hora de Guatemala y los agrupa por día.

En Client Credentials no hay refresh token. Cuando el token se vence, Reportes simplemente pide otro.

## 6. Validación del JWT en Catálogo

Catálogo valida el token en un filtro de Spring Security que corre antes de cualquier endpoint. Ese filtro cumple el papel del interceptor: ningún método de negocio revisa tokens por su cuenta.

1. **Lectura:** saca el token del header `Authorization: Bearer ...`. Si no viene, responde 401.
2. **Firma:** la verifica con las llaves públicas del endpoint JWKS de Keycloak (`/protocol/openid-connect/certs`). Las llaves se guardan en caché. Cuando llega un token con un `kid` que no está en la caché (por ejemplo, porque rotaron la llave), las vuelve a descargar.
3. **Claims:** revisa que `iss` sea `http://localhost:18080/realms/ticketera`, que `aud` incluya `ticketera-catalogo` y que el token no esté vencido (`exp`).
4. **Respuestas:**
   - **401 UNAUTHENTICATED:** el token falta, está vencido, tiene una firma inválida o un `iss` o `aud` incorrecto. Va con el header `WWW-Authenticate: Bearer error="invalid_token"`.
   - **403 PERMISSION_DENIED:** el token es válido pero el rol no alcanza para el método. Va con `WWW-Authenticate: Bearer error="insufficient_scope"`.
5. **Plazo:** si la petición trae `X-Timeout-Ms` y el plazo se agota antes de terminar, Catálogo responde 504 con `{"codigo":"DEADLINE_EXCEEDED"}`.

Los detalles de los endpoints y del formato de los eventos están en [catalogo-api.md](catalogo-api.md).

## 7. Matriz de permisos por rol y método

| Método | Endpoint | comprador | organizador | administrador | Cuenta de servicio de Reportes (comprador) |
|---|---|---|---|---|---|
| ListarEventos | `GET /eventos` | Sí | Sí | Sí | Sí |
| ObtenerEvento | `GET /eventos/{id}` | Sí | Sí | Sí | Sí |
| CrearEvento | `POST /eventos` | No (403) | Sí | Sí | No (403) |
| CancelarEvento | `PATCH /eventos/{id}/cancelar` | No (403) | No (403) | Sí | No (403) |

La matriz se define en un solo lugar: la configuración de seguridad de Catálogo, que relaciona cada ruta y método HTTP con los roles permitidos. Los roles salen del claim `realm_access.roles` del token. Para cambiar un permiso se toca solo esa configuración, no cada endpoint.

## 8. Servicio de Reportes

Reportes está en Go, un lenguaje distinto al de Catálogo, como pide el enunciado. Usa solo la librería estándar. El detalle de variables, errores y ejecución está en [reportes/README.md](../reportes/README.md).

- **Endpoint:** `GET /reportes/eventos-por-fecha` devuelve el total de eventos y, por cada día, cuántos hay activos y cuántos cancelados. Los días se calculan en `America/Guatemala`: un evento a las 00:30 UTC del 5 de diciembre cuenta para el 4 de diciembre.
- **Reutilización del token:** el header `X-Solicitudes-Token` dice cuántas veces se pidió token a Keycloak desde que arrancó el servicio. Si se llama al reporte varias veces y el número no sube, el token se está reutilizando.
- **Concurrencia:** si llegan varias peticiones a la vez sin token, solo una va a Keycloak y las demás esperan ese mismo token.
- **Errores claros:** Reportes nunca devuelve una lista vacía cuando algo falló. Responde con un código que dice qué parte falló:

| Status | Código | Qué significa |
|---|---|---|
| 502 | `TOKEN_SERVICIO_RECHAZADO` | Keycloak rechazó el client_id o el secret |
| 503 | `IDENTIDAD_NO_DISPONIBLE` | No se pudo llegar a Keycloak |
| 502 | `CATALOGO_UNAUTHENTICATED` | Catálogo rechazó el token aun después del reintento (audiencia, issuer o llave) |
| 502 | `CATALOGO_PERMISSION_DENIED` | La cuenta de servicio no tiene el rol necesario |
| 504 | `DEADLINE_EXCEEDED` | Se agotó el plazo |
| 503 | `CATALOGO_NO_DISPONIBLE` | Catálogo o su base de datos no responden |

- **Logs seguros:** los logs salen en JSON y nunca incluyen el token, el secret ni el header `Authorization`.
- **Imagen:** distroless, sin shell y con usuario sin privilegios. El healthcheck lo hace el mismo binario (`/reportes -healthcheck`).

## 9. Matriz de decisiones técnicas

| Decisión | Alternativas | Qué se eligió | Por qué |
|---|---|---|---|
| ¿Por qué OpenID Connect frente a sesiones o SAML? | Sesiones en el servidor, SAML, OIDC | OIDC sobre OAuth 2.0 con Keycloak | Las sesiones necesitan un almacén compartido y cookies, y no sirven para que un servicio llame a otro. SAML usa XML y está pensado para SSO web empresarial; no encaja con SPA ni con comunicación entre servicios. OIDC usa JWT en JSON, tiene un flujo para usuarios (Authorization Code + PKCE) y otro para servicios (Client Credentials), y cada servicio valida el token localmente con JWKS sin preguntarle a Keycloak en cada petición |
| ¿Qué limitación tiene un JWT sin estado frente a la revocación inmediata, y cómo se mitiga? | Introspección en cada petición, lista de revocación, tokens cortos | Tokens cortos + refresh token revocable | Como Catálogo valida el token por su cuenta, no se entera si se le quitó un rol al usuario o si se cerró su sesión: el token sigue sirviendo hasta su `exp`. Se mitiga con un access token de solo 5 minutos, con el refresh token revocable en Keycloak (logout) y rotando la llave si se compromete. Si hiciera falta revocar al instante, se podría usar introspección, pero eso cuesta una llamada a Keycloak por petición |
| Transporte entre servicios | gRPC con Protobuf, HTTP REST con JSON | HTTP REST con JSON | El enunciado describe Catálogo en HTTP. Además es más fácil de probar con Postman y de consumir desde el frontend. Se conserva `proto/catalogo.proto` como contrato de referencia. Ver [ADR-001](adr/ADR-001-transporte-comunicacion.md) |
| Lenguaje de Reportes | Go, Rust, .NET | Go | Tiene que ser distinto al de Catálogo. Go tiene todo lo necesario en la librería estándar (HTTP, JSON, contextos con plazo, logs) y genera un binario estático que corre en una imagen mínima |
| Issuer del token | Dejar que Keycloak use la URL de cada petición, fijarlo | `KC_HOSTNAME` fijo en `http://localhost:18080` | Los tokens se piden desde afuera (Postman, navegador) y desde adentro de Docker. Con el issuer fijo, todos llevan el mismo `iss` y Catálogo lo valida contra un solo valor, sin desactivar esa validación |
| Renovación del token de Reportes | Pedir uno por llamada, renovarlo cuando falle, renovarlo antes de vencer | Caché en memoria, renovación 30 s antes de `exp` | Pedir uno por llamada carga a Keycloak, y esperar a que falle provoca errores evitables. Con margen nunca se usa un token a punto de vencer |
| Manejo de secretos | Secretos en archivos del repo, variables de entorno | Variables de entorno con `.env` local y `.env.example` sin valores | El enunciado prohíbe secretos en el repositorio. `scripts/init-env.sh` genera valores aleatorios y el realm los toma por sustitución |

## 10. Pruebas

**Colección de Postman:** [postman/ticketera.postman_collection.json](../postman/ticketera.postman_collection.json). Tiene tres carpetas:

1. **Identidad:** discovery, JWKS, token de la cuenta de servicio (revisa `iss`, `aud`, `azp`, el rol, que dure 300 s y que no traiga refresh token), secret incorrecto y userinfo con y sin token de usuario.
2. **Catálogo:** peticiones sin token y con token inválido (401). Además hay una subcarpeta por usuario (`organizador1`, `comprador1`, `admin1`) que prueba la matriz de permisos completa: crear, obtener, cancelar (y cancelar otra vez), 400, 403, 404 y el plazo agotado (504).
3. **Reportes:** Catálogo con el token de servicio, health, el reporte, el reporte otra vez (comprueba que `X-Solicitudes-Token` no sube) y un modo diagnóstico para las fallas.

Cómo usarla:
1. Importarla en Postman.
2. Poner el `client_secret` como valor actual en las variables de la colección.
3. En cada subcarpeta de usuario, sacar el token con *Get New Access Token* (abre el login de Keycloak).
4. Correrla con el Runner.

**Scripts de identidad:**

```bash
python3 -I scripts/identity_test.py   # revisa iss, aud, vida del token, PKCE obligatorio, password grant deshabilitado
python3 -I scripts/token_info.py      # muestra los claims de un token sin imprimir el token completo
```

**Pruebas de Reportes:** `cd reportes && go test -race ./...` (configuración, caché del token, cliente de Catálogo, resumen por fecha y endpoint).

## 11. Diagnóstico de fallas

Para practicar estas fallas está `./scripts/simular-fallas.sh` con las acciones `rol-quitar`, `audiencia-cambiar` y `llave-rotar`. Cada una tiene su `-restaurar`.

| Falla | Qué se ve | Cómo se confirma | Cómo se corrige |
|---|---|---|---|
| Rotaron la llave del realm | Si Catálogo recarga el JWKS, nada falla. Si no, 401 con `invalid_token` | El `kid` del token nuevo no coincide con el de las llaves que Catálogo tenía en caché: `python3 -I scripts/token_info.py` y `docker compose logs catalogo` | Catálogo tiene que volver a descargar el JWKS. Si quedaron tokens firmados con una llave eliminada, se pide un token nuevo |
| Le quitaron un rol al usuario | 403 `insufficient_scope` en el método que necesitaba ese rol. Reportes responde 502 `CATALOGO_PERMISSION_DENIED` | `realm_access.roles` del token nuevo ya no tiene el rol | Volver a asignar el rol en Keycloak (consola de administración, Users → Role mapping) y pedir un token nuevo |
| Cambiaron la audiencia del cliente | 401 `invalid_token` en Catálogo. Reportes responde 502 `CATALOGO_UNAUTHENTICATED` y en su log aparece "revisar audiencia, issuer o JWKS" | El `aud` del token ya no incluye `ticketera-catalogo` | Volver a poner `ticketera-catalogo` en el mapper de audiencia del cliente |

Un detalle importante: quitar un rol o cambiar la audiencia **no** cambia los tokens que ya estaban emitidos. Siguen sirviendo hasta su `exp`, o sea, un máximo de 5 minutos. Por eso siempre se prueba con un token nuevo.

Comandos útiles:

```bash
docker compose ps                                   # estado y healthcheck de cada contenedor
docker compose logs --no-log-prefix reportes | jq -c '{msg, codigo, detalle}'   # logs de Reportes resumidos
docker compose logs catalogo --tail 50              # por qué Catálogo rechazó el token
docker compose logs keycloak --tail 50              # errores del realm o de la importación
```

## 12. Conclusiones

- Al centralizar la identidad en Keycloak, los servicios no manejan contraseñas: solo validan tokens firmados. Si mañana se agrega otro servicio, le basta conocer el issuer, la audiencia y el JWKS.
- PKCE es lo que permite usar Authorization Code en un cliente público sin secret, y Client Credentials es lo que permite que un servicio se identifique sin un usuario. Los dos terminan en el mismo tipo de token, y Catálogo los valida igual.
- La validación local con JWKS hace que Catálogo no dependa de Keycloak en cada petición. A cambio, un token no se puede revocar al instante, y por eso conviene que dure poco.
- Muchas de las fallas que se pueden presentar (audiencia, issuer, roles, rotación de llave) no se ven en el código sino en la configuración. Tener los claims del token a mano y logs claros, sin datos sensibles, es lo que permite encontrarlas rápido.
- Reutilizar el token con un margen antes de que venza baja la carga sobre Keycloak y evita errores por tokens vencidos a mitad de una llamada.
