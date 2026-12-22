#!/usr/bin/env bash
# Instala o actualiza Jenkins con su chart oficial en el namespace jenkins (T07). Es idempotente.
# Uso: scripts/instalar-jenkins.sh
# Antes: scripts/crear-cluster.sh y scripts/cargar-credenciales.sh (el Secret jenkins-credenciales debe existir,
# porque el controller lo monta para que JCasC cree las credenciales).
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib/comun.sh
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl helm
exigir_contexto

CHART_VERSION=5.15.20

if ! kubectl -n jenkins get secret jenkins-credenciales >/dev/null 2>&1; then
    echo "Falta el Secret jenkins/jenkins-credenciales: ejecutar antes scripts/cargar-credenciales.sh" >&2
    exit 2
fi

# Administrador con contraseña aleatoria; si el Secret ya existe se conserva. El valor no pasa por argumentos.
if ! kubectl -n jenkins get secret jenkins-admin >/dev/null 2>&1; then
    temporal=$(mktemp -d)
    trap 'rm -rf "$temporal"' EXIT
    printf admin >"$temporal/jenkins-admin-user"
    # 18 bytes al azar dan 24 caracteres en base64, sin recortar
    head -c 18 /dev/urandom | base64 | tr '/+' '_-' | tr -d '\n' >"$temporal/jenkins-admin-password"
    kubectl -n jenkins create secret generic jenkins-admin \
        --from-file="$temporal/jenkins-admin-user" --from-file="$temporal/jenkins-admin-password" >/dev/null
    echo "Secret jenkins/jenkins-admin creado"
fi

# El primer arranque descarga los plugins: puede tardar varios minutos
helm upgrade --install jenkins jenkins --repo https://charts.jenkins.io --version "$CHART_VERSION" \
    -n jenkins -f "$P5_DIR/infra/jenkins/values.yaml" --wait --timeout 15m
kubectl -n jenkins get pods,svc

cat <<'FIN'
Jenkins: http://localhost:30880 (usuario admin)
Contraseña:
  kubectl -n jenkins get secret jenkins-admin -o jsonpath='{.data.jenkins-admin-password}' | base64 -d; echo
FIN
