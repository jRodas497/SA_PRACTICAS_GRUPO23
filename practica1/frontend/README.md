# Frontend de la ticketera

Interfaz React para iniciar sesión en Keycloak y probar las operaciones del
Catálogo desde el navegador. El inicio de sesión usa Authorization Code con
PKCE; las contraseñas se introducen en Keycloak, no en el frontend.

## Probar localmente

Desde la raíz del repositorio, con `.env` configurado:

```bash
docker compose --profile frontend up -d --build
docker compose ps
```

Abre `http://localhost:3000` e inicia sesión con un usuario del realm
`ticketera`. Si necesitas la contraseña local de los usuarios de prueba, desde
la raíz ejecuta `sed -n 's/^DEV_USER_PASSWORD=//p' .env`. No compartas el
archivo `.env` ni los tokens. Catálogo debe permitir el origen del frontend
mediante `CATALOGO_CORS_ORIGIN` (por defecto `http://localhost:3000`).

## Operaciones por rol

- `comprador1`: listar eventos y consultar su detalle.
- `organizador1`: listar, consultar detalle y crear eventos.
- `admin1`: listar, consultar detalle, crear y cancelar eventos activos.

Para crear un evento, rellena el formulario con nombre, descripción opcional,
fecha y hora de Guatemala y ubicación. La tabla se actualiza al guardar. Para
consultar uno, pulsa **Ver detalle**. Como administrador, pulsa **Cancelar
evento** y confirma; el registro permanece con estado cancelado.

Ocultar acciones en el frontend facilita el uso; la autorización efectiva la
realiza Catálogo al verificar el token y el rol en cada solicitud.

## Desarrollo

`src/App.tsx` contiene el formulario, la tabla y las llamadas HTTP; `src/auth.ts`
configura OIDC. `src/index.css` mantiene los estilos. La aplicación obtiene sus
URLs desde la configuración pública que se sirve en `/config.js`.
