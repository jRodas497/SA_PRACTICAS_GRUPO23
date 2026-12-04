#!/usr/bin/env bash
# Simula (y restaura) las fallas que el auxiliar puede introducir. SOLO entorno de prueba.
# Uso: ./scripts/simular-fallas.sh {rol-quitar|rol-restaurar|audiencia-cambiar|audiencia-restaurar|llave-rotar|llave-restaurar}
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; . ./.env; set +a
K() { docker compose exec -T -e KCADM_PW="$KC_ADMIN_PASSWORD" keycloak bash -c "$1"; }
LOGIN='/opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master --user "'"$KC_ADMIN_USER"'" --password "$KCADM_PW" >/dev/null && '
KC="$LOGIN /opt/keycloak/bin/kcadm.sh"
case "${1:-}" in
  rol-quitar)     K "$KC remove-roles -r ticketera --uusername admin1 --rolename administrador" ;;
  rol-restaurar)  K "$KC add-roles -r ticketera --uusername admin1 --rolename administrador" ;;
  audiencia-cambiar|audiencia-restaurar)
    aud=ticketera-catalogo; [ "$1" = audiencia-cambiar ] && aud=otro-servicio
    K "cid=\$($KC get clients -r ticketera -q clientId=ticketera-reportes --fields id --format csv --noquotes);
       mid=\$($KC get clients/\$cid/protocol-mappers/models -r ticketera --fields id,name --format csv --noquotes | grep audiencia-catalogo | cut -d, -f1);
       /opt/keycloak/bin/kcadm.sh update clients/\$cid/protocol-mappers/models/\$mid -r ticketera -s 'config.\"included.custom.audience\"=$aud'" ;;
  llave-rotar)
    K "$KC create components -r ticketera -s name=rsa-rotada -s providerId=rsa-generated -s providerType=org.keycloak.keys.KeyProvider -s 'config.priority=[\"200\"]'" ;;
  llave-restaurar)
    K "id=\$($KC get components -r ticketera -q name=rsa-rotada --fields id --format csv --noquotes); /opt/keycloak/bin/kcadm.sh delete components/\$id -r ticketera" ;;
  *) sed -n '2,3p' "$0"; exit 2 ;;
esac
echo "hecho: $1"
