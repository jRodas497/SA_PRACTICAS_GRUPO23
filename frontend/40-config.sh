#!/bin/sh
# Genera config.js con SOLO configuración pública (sin secretos) al arrancar el contenedor.
set -eu
cat > /usr/share/nginx/html/config.js <<CFG
window.APP_CONFIG = {
  keycloakUrl: "${KEYCLOAK_PUBLIC_URL}",
  realm: "ticketera",
  clientId: "${WEB_CLIENT_ID}",
  catalogoUrl: "${CATALOGO_PUBLIC_URL}"
};
CFG
