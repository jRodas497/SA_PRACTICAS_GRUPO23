# Keycloak, identidad y Compose

## 1. Qué contiene el realm `ticketera`

- Roles `comprador`, `organizador`, `administrador`; usuarios `comprador1`, `organizador1`, `admin1` (un rol cada uno).
- `ticketera-web`: cliente **público**, solo Authorization Code con **PKCE S256** obligatorio; sin password grant,
  sin implicit, sin secret. Redirect URIs concretas: `http://localhost:3000/*` (frontend),
  `https://oauth.pstmn.io/v1/callback` (Postman), `http://localhost:18999/callback`.
- `ticketera-reportes`: cliente **confidencial**, solo Client Credentials; su cuenta de servicio tiene el rol `comprador`.
- Ambos clientes tienen un *audience mapper* → `aud = ticketera-catalogo`. Access token de 300 s.
- El JSON no contiene secretos: contraseñas y secret usan `${DEV_USER_PASSWORD}` y `${REPORTES_CLIENT_SECRET}`,
  que Keycloak sustituye desde el entorno al importar. **Nunca** subir un export hecho desde la consola
  (incluye secretos/hashes); editar el JSON declarativo.
- La importación solo ocurre si el realm no existe (`IGNORE_EXISTING`). Para reiniciar desde cero (solo pruebas):
  `docker compose down -v`.

## 2. Compose

- `postgres` (17): base `catalogo` para eventos y base `keycloak` con usuario propio (creada por
  [infra/postgres/10-keycloak-db.sh](../infra/postgres/10-keycloak-db.sh), idempotente, solo en volumen vacío).
  Volumen `pgdata`: los datos sobreviven a `restart` y `down`.
- `keycloak` (26.8.2, `start-dev`, DB PostgreSQL): healthcheck sobre `/health/ready` (puerto de gestión 9000).
- `catalogo` espera healthy a postgres y keycloak; `reportes` espera a keycloak. Aun así, los servicios deben
  reintentar de forma acotada: el orden de arranque no garantiza disponibilidad.
- Red interna `interna`; solo se publican Keycloak, Catálogo (y frontend opcional) en `127.0.0.1`.
- Catálogo ejecuta sus migraciones (Flyway); Reportes nunca accede a la BD.

## 3. Pruebas de identidad (T06)

```bash
python3 -I scripts/identity_test.py
python3 -I scripts/token_info.py
```

Resultado esperado: todo `PASS`. Verifica `iss`, `aud`, `exp-iat = 300`, rol, `azp`, que sin PKCE se rechaza,
que password grant está deshabilitado, que el refresh de usuario funciona y se invalida con logout, y que la
cuenta de servicio solo tiene `comprador` y no recibe refresh token.

**Tokens reales para Postman (sin guardarlos en el repo):** importar la colección, definir `client_secret`
(valor *current*, local) y ejecutar "Client Credentials". Para usuarios: pestaña *Authorization* de la colección →
*Get New Access Token* (PKCE, login alojado en Keycloak). No exportar entornos con tokens ni secrets.

### Simulación de fallas y recuperación

`./scripts/simular-fallas.sh <acción>` (solo entorno de prueba; usa kcadm dentro del contenedor):

| Falla | Acción | Síntoma con token **nuevo** | Restaurar |
|---|---|---|---|
| Rol retirado | `rol-quitar` | `admin1` sin `administrador` → 403 en cancelar | `rol-restaurar` |
| Audiencia cambiada | `audiencia-cambiar` | Reportes con `aud=otro-servicio` → 401 en Catálogo | `audiencia-restaurar` |
| Rotación de llave | `llave-rotar` | Token con `kid` nuevo; Catálogo debe recargar JWKS (si no, 401) | `llave-restaurar` |

Comprobado: cada acción cambia el token nuevo como se indica y la restauración devuelve el estado original.
Diagnóstico: comparar `iss`, `aud`, `realm_access.roles` y `kid` del token (`token_info.py`) con lo que Catálogo
exige y revisar sus logs (sin volcar `Authorization` ni secrets).

**Tokens antiguos:** retirar un rol o cambiar la audiencia **no** altera un JWT ya emitido; sigue válido hasta
`exp` (máx. 5 min). Probar siempre con un token nuevo. Tras restaurar una llave eliminada, los tokens firmados con
ella dejan de validar.

## 4. Decisiones

**¿Por qué OpenID Connect frente a sesiones o SAML?** Las sesiones de servidor atan la autenticación a un
almacén compartido y a cookies (mal ajuste para APIs y servicios entre sí). SAML es XML, pesado y pensado para SSO
web empresarial; no encaja con clientes SPA/móviles ni con M2M. OIDC (sobre OAuth 2.0) usa JSON/JWT, tiene
Authorization Code + PKCE para usuarios, Client Credentials para servicios, y los tokens se validan localmente
con JWKS sin consultar al emisor en cada petición.

**Limitación del JWT sin estado y mitigación:** no se puede revocar antes de `exp` porque la validación es local.
Mitigación: access token corto (5 min), refresh token revocable en Keycloak (logout/sesión finalizada) y rotación
de llaves en caso de compromiso; si se necesitara revocación inmediata, introspección o lista de revocación (fuera
del alcance).

## 5. Frontend mínimo (React)

[frontend/](../frontend): React + TypeScript (Vite, pnpm) con `oidc-client-ts`; sin login propio. Redirige al login de
Keycloak (Authorization Code + PKCE S256 + `state`), procesa el callback, muestra usuario, roles, estado y
expiración, renueva con refresh token 30 s antes de vencer (`automaticSilentRenew`), cierra sesión con
`end_session`, y opcionalmente lista `GET /eventos` con Bearer. Los tokens solo viven en memoria. La configuración
pública (`config.js`) se genera al arrancar el contenedor; no hay secretos. Requiere CORS en Catálogo para consultar eventos desde el navegador.

- Docker: `docker compose --profile frontend up --build` → http://localhost:3000
- Desarrollo: `cd frontend && pnpm install && pnpm dev` (puerto 3000, el mismo redirect URI del realm).
