#!/usr/bin/env bash
# Carga las credenciales de Jenkins (T08) en el Secret jenkins/jenkins-credenciales. JCasC las convierte en
# Jenkins Credentials: github-lectura, registro-imagenes y kubeconfig-despliegue. Ningún valor pasa por
# argumentos, queda en el repositorio ni se muestra.
# Uso:
#   scripts/cargar-credenciales.sh [archivo.env]   crea o reemplaza el Secret y, si Jenkins corre, recarga JCasC
#   scripts/cargar-credenciales.sh --recargar      solo recarga JCasC, por ejemplo después de borrar una credencial
# El archivo .env (por defecto ~/.config/ticketera-p5/credenciales.env, fuera del repositorio) define:
#   GITHUB_USUARIO, GITHUB_TOKEN       token de solo lectura del repositorio (fine-grained, Contents: read)
#   REGISTRO_USUARIO, REGISTRO_TOKEN   cuenta y token del registro con permiso para publicar paquetes
#   TOKEN_DURACION                     opcional: vigencia del token de jenkins-despliegue (por defecto 720h)
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib/comun.sh
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl base64 sha256sum
exigir_contexto

POD=jenkins-0
ARCHIVO_MONTADO=/run/secrets/additional/jenkins-credenciales-kubeconfig

jenkins_corriendo() {
    [ "$(kubectl -n jenkins get pod "$POD" -o jsonpath='{.status.containerStatuses[?(@.name=="jenkins")].ready}' 2>/dev/null)" = true ]
}

# recargar: pide a JCasC que vuelva a aplicar su configuración. Usa el token de recarga que el chart define
# con el nombre del pod (-Dcasc.reload.token), el mismo que usa su sidecar.
recargar() {
    kubectl -n jenkins exec "$POD" -c jenkins -- \
        curl -fsS -o /dev/null -X POST "http://localhost:8080/reload-configuration-as-code/?casc-reload-token=$POD"
    echo "JCasC recargado: credenciales github-lectura, registro-imagenes y kubeconfig-despliegue"
}

if [ "${1:-}" = "--recargar" ]; then
    jenkins_corriendo || { echo "Jenkins no está listo en jenkins/$POD" >&2; exit 1; }
    recargar
    exit 0
fi

ARCHIVO=${1:-$HOME/.config/ticketera-p5/credenciales.env}
if [ -f "$ARCHIVO" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$ARCHIVO"
    set +a
fi
faltan=()
for variable in GITHUB_USUARIO GITHUB_TOKEN REGISTRO_USUARIO REGISTRO_TOKEN; do
    [ -n "${!variable:-}" ] || faltan+=("$variable")
done
if [ ${#faltan[@]} -gt 0 ]; then
    echo "Faltan variables: ${faltan[*]} (en el entorno o en $ARCHIVO)" >&2
    exit 2
fi
kubectl -n jenkins get serviceaccount jenkins-despliegue >/dev/null

temporal=$(mktemp -d)
trap 'rm -rf "$temporal"' EXIT
umask 077

# Kubeconfig de jenkins-despliegue: token con vigencia (TokenRequest) y la dirección interna de la API,
# porque Helm corre dentro de un pod agente del mismo clúster
token=$(kubectl -n jenkins create token jenkins-despliegue --duration="${TOKEN_DURACION:-720h}")
ca=$(kubectl -n jenkins get configmap kube-root-ca.crt -o jsonpath='{.data.ca\.crt}' | base64 -w0)
cat >"$temporal/kubeconfig" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: $P5_CLUSTER
    cluster:
      server: https://kubernetes.default.svc
      certificate-authority-data: $ca
users:
  - name: jenkins-despliegue
    user:
      token: $token
contexts:
  - name: staging
    context: { cluster: $P5_CLUSTER, user: jenkins-despliegue, namespace: staging }
  - name: produccion
    context: { cluster: $P5_CLUSTER, user: jenkins-despliegue, namespace: produccion }
current-context: staging
EOF
unset token
printf '%s' "$GITHUB_USUARIO" >"$temporal/github-usuario"
printf '%s' "$GITHUB_TOKEN" >"$temporal/github-token"
printf '%s' "$REGISTRO_USUARIO" >"$temporal/registro-usuario"
printf '%s' "$REGISTRO_TOKEN" >"$temporal/registro-token"

kubectl -n jenkins create secret generic jenkins-credenciales --dry-run=client -o yaml \
    --from-file="$temporal/github-usuario" --from-file="$temporal/github-token" \
    --from-file="$temporal/registro-usuario" --from-file="$temporal/registro-token" \
    --from-file="$temporal/kubeconfig" | kubectl apply -f - >/dev/null
echo "Secret jenkins/jenkins-credenciales aplicado (token de jenkins-despliegue por ${TOKEN_DURACION:-720h})"

if ! jenkins_corriendo; then
    echo "Jenkins todavía no corre: tomará las credenciales al instalarse (scripts/instalar-jenkins.sh)"
    exit 0
fi
# El kubelet actualiza el Secret montado en menos de dos minutos; se recarga cuando el archivo ya cambió
esperado=$(sha256sum "$temporal/kubeconfig" | cut -d' ' -f1)
for _ in $(seq 60); do
    montado=$(kubectl -n jenkins exec "$POD" -c jenkins -- sha256sum "$ARCHIVO_MONTADO" 2>/dev/null | cut -d' ' -f1 || true)
    [ "$montado" = "$esperado" ] && break
    sleep 3
done
if [ "$montado" != "$esperado" ]; then
    echo "El Secret montado en $POD no se actualizó a tiempo; repetir con --recargar en un minuto" >&2
    exit 1
fi
recargar
