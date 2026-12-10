# SA_PRACTICA1_GRUPO23 — Ticketera: identidad con Keycloak

Repositorio de la Práctica 1. Esta rama (`feature/identity-compose`) aporta Keycloak, PostgreSQL,
`docker-compose.yml`, frontend mínimo PKCE y pruebas de identidad. Catálogo (`./catalogo`) y
Reportes (`./reportes`) con su propio Dockerfile.

## Arranque

```bash
./scripts/init-env.sh        # crea .env con secretos locales aleatorios (no se versiona)
docker compose up --build    # Keycloak + PostgreSQL + Catálogo + Reportes
# opcional, frontend PKCE: docker compose --profile frontend up --build
```

El realm `ticketera` se importa solo desde [infra/keycloak/ticketera-realm.json](infra/keycloak/ticketera-realm.json);
no hay pasos manuales en la consola. Los secretos entran por variables de entorno (`.env`, ver [.env.example](.env.example)).

> `docker compose up` completo requiere que existan `catalogo/Dockerfile` y `reportes/Dockerfile`.
> Para trabajar solo la identidad: `docker compose up postgres keycloak`.

| Servicio | URL (solo localhost) |
|---|---|
| Keycloak (admin: `KC_ADMIN_USER`) | http://localhost:18080 |
| Catálogo | http://localhost:18081 |
| Frontend React PKCE (perfil `frontend`) | http://localhost:3000 |

PostgreSQL no se publica; solo es accesible en la red interna de Compose.

## Contrato de identidad

| Dato | Valor |
|---|---|
| Realm | `ticketera` |
| Issuer (= claim `iss`, idéntico para navegador y contenedores) | `http://localhost:18080/realms/ticketera` |
| JWKS (desde contenedores) | `http://keycloak:8080/realms/ticketera/protocol/openid-connect/certs` |
| Token endpoint (desde contenedores) | `http://keycloak:8080/realms/ticketera/protocol/openid-connect/token` |
| Clientes | `ticketera-web` (público, PKCE S256), `ticketera-reportes` (confidencial, Client Credentials) |
| Audiencia de Catálogo (`aud`) | `ticketera-catalogo` (`azp` es el cliente; no confundir) |
| Roles | `realm_access.roles`: `comprador`, `organizador`, `administrador` |
| Vida del access token | 300 s; los usuarios renuevan con refresh token, Reportes con nuevo Client Credentials |
| Rol de Reportes | `comprador` (solo lectura); nunca administrador |

El issuer se mantiene canónico aunque el token se pida a `keycloak:8080` (`KC_HOSTNAME` fijo), por lo que
**no hay que desactivar la validación de `iss`**. Variables: ver [.env.example](.env.example).

Usuarios de prueba: `comprador1`, `organizador1`, `admin1`; contraseña = `DEV_USER_PASSWORD` de tu `.env`.

## Documentación

- [docs/identidad.md](docs/identidad.md): Keycloak, Compose, pruebas, troubleshooting, restauración, OIDC vs sesiones/SAML y revocación.
- Diagramas (fuente Mermaid): [PKCE](docs/diagrams/PKCE.png), [Credenciales de clientes](docs/diagrams/credenciales-cliente.png).
- Postman: [postman/identidad.postman_collection.json](postman/identidad.postman_collection.json).
