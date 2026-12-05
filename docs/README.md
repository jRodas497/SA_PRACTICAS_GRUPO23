# Documentación — Práctica 1: identidad y autorización con Keycloak

Este documento reúne en un solo lugar lo que pide la entrega: los diagramas de secuencia, la matriz de permisos y las
respuestas a las dos preguntas de decisiones técnicas.

## Índice

1. [Diagramas de secuencia](#1-diagramas-de-secuencia)
   - [Authorization Code con PKCE](#11-authorization-code-con-pkce)
   - [Client Credentials entre Reportes y Catálogo](#12-client-credentials-entre-reportes-y-catálogo)
2. [Matriz de permisos por rol y endpoint](#2-matriz-de-permisos-por-rol-y-endpoint)
3. [Matriz de decisiones técnicas](#3-matriz-de-decisiones-técnicas)
   - [¿Por qué OpenID Connect frente a sesiones o SAML?](#31-por-qué-openid-connect-frente-a-sesiones-o-saml)
   - [¿Qué limitación tiene un JWT sin estado frente a la revocación inmediata y cómo se mitiga?](#32-qué-limitación-tiene-un-jwt-sin-estado-frente-a-la-revocación-inmediata-y-cómo-se-mitiga)

---

## 1. Diagramas de secuencia

Archivo fuente editable de ambos diagramas: [diagrams/diagramas-ticketera.drawio](diagrams/diagramas-ticketera.drawio)
(se abre con draw.io). Las imágenes PNG son su exportación.

### 1.1 Authorization Code con PKCE

![Flujo Authorization Code con PKCE](diagrams/PKCE.png)

Es el flujo de los usuarios. El frontend corre en el navegador y no puede guardar un secret, por eso usa PKCE:

1. El usuario inicia sesión. El cliente público `ticketera-web` genera un `code_verifier` aleatorio, calcula su
   `code_challenge` (S256) y un `state`.
2. Redirige a Keycloak (`GET /auth`) con `response_type=code`, el `code_challenge` y el `state`.
3. El usuario escribe sus credenciales **solo en la pantalla de Keycloak**; la aplicación no tiene login propio.
4. Keycloak redirige con `code` y `state`. El cliente comprueba que el `state` sea el que envió.
5. El cliente canjea el código en `POST /token` enviando el `code_verifier`. Keycloak lo compara con el
   `code_challenge`; un código robado en la redirección no sirve sin el verifier.
6. Keycloak entrega access token (300 s, `aud=ticketera-catalogo`), ID token y refresh token.
7. El cliente llama a Catálogo con `Authorization: Bearer <access_token>`; Catálogo valida firma (JWKS), `iss`,
   `aud`, `exp` y rol, y responde 200, 401 o 403. El ID token **no** se usa como credencial de Catálogo.
8. Antes de vencer, el cliente renueva con el refresh token. Al cerrar sesión llama a `/logout` con `id_token_hint`.

### 1.2 Client Credentials entre Reportes y Catálogo

![Flujo Client Credentials](diagrams/credenciales-cliente.png)

No hay usuario: Reportes se identifica con su propio `client_id` y `client_secret`.

1. Reportes pide su token a Keycloak con `grant_type=client_credentials`.
2. Keycloak responde con un access token de 300 s, `aud=ticketera-catalogo` y el rol `comprador` (solo lectura).
3. Reportes llama a `GET /eventos` con el Bearer.
4. Catálogo valida el token con las llaves JWKS de Keycloak, que mantiene en caché y vuelve a descargar si aparece
   un `kid` desconocido (rotación de llave).
5. Catálogo responde con los eventos.
6. Reportes **reutiliza** el token y solo pide uno nuevo cuando está por vencer. Client Credentials no entrega
   refresh token: renovar es volver a pedir el token.

---

## 2. Matriz de permisos por rol y endpoint

| Método | Endpoint | `comprador` | `organizador` | `administrador` | Cuenta de servicio de Reportes (`comprador`) |
|---|---|:---:|:---:|:---:|:---:|
| ListarEventos | `GET /eventos` | Sí | Sí | Sí | Sí |
| ObtenerEvento | `GET /eventos/{id}` | Sí | Sí | Sí | Sí |
| CrearEvento | `POST /eventos` | No (403) | Sí | Sí | No (403) |
| CancelarEvento | `PATCH /eventos/{id}/cancelar` | No (403) | No (403) | Sí | No (403) |

Reglas de respuesta:

- **401 Unauthorized** (con `WWW-Authenticate: Bearer`): el token falta, está vencido, tiene una firma inválida o un
  `iss`/`aud` incorrecto.
- **403 Forbidden**: el token es válido, pero el rol no alcanza para ese método y ruta.

La matriz se define **en un solo lugar**, la configuración de seguridad de Catálogo, por método HTTP y ruta; no está
repartida en los handlers. Los roles se leen del claim `realm_access.roles` del token.

---

## 3. Matriz de decisiones técnicas

### 3.1 ¿Por qué OpenID Connect frente a sesiones o SAML?

| Opción | Limitación para este sistema |
|---|---|
| **Sesiones de servidor** | Atan la autenticación a un almacén de sesiones compartido y a cookies. Sirven poco para APIs y para que un servicio llame a otro, y cada servicio tendría que consultar ese almacén. |
| **SAML** | Está basado en XML y es pesado; está pensado para SSO web empresarial. No encaja con una SPA ni con la comunicación entre servicios. |
| **OpenID Connect (sobre OAuth 2.0)** ✔ | Usa JSON/JWT, ofrece Authorization Code + PKCE para usuarios y Client Credentials para servicios, y cada servicio valida el token **localmente** con JWKS, sin consultar a Keycloak en cada petición. |

**Decisión:** OIDC sobre OAuth 2.0 con Keycloak como único emisor de tokens. Ningún servicio guarda contraseñas ni
emite tokens propios.

### 3.2 ¿Qué limitación tiene un JWT sin estado frente a la revocación inmediata y cómo se mitiga?

**Limitación.** Como Catálogo valida el token por su cuenta (firma y claims), no se entera de lo que ocurra después
en Keycloak. Si se quita un rol, se cambia la audiencia o se cierra la sesión de un usuario, el token ya emitido
sigue siendo válido hasta su `exp`. La validación local no permite revocación inmediata.

**Mitigación.**

| Mecanismo | Efecto |
|---|---|
| Access token corto (5 min, 300 s) | Reduce la ventana en la que un token revocado sigue sirviendo. |
| Refresh token revocable en Keycloak | Al cerrar sesión o terminar la sesión del usuario, no se pueden obtener tokens nuevos. |
| Rotación de la llave del realm | Si una llave se compromete, los tokens firmados con ella dejan de validar. |
| Probar siempre con un token nuevo | Un cambio de rol o de audiencia solo se refleja en los tokens emitidos después. |

Si hiciera falta revocar al instante, habría que usar introspección del token o una lista de revocación, a costa de
una consulta a Keycloak por petición.

