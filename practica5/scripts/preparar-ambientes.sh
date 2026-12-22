#!/usr/bin/env bash
# Prepara staging y produccion para los servicios (T09): los Secrets de la base y el PostgreSQL de cada ambiente.
# Es idempotente: un Secret que ya existe se conserva, porque su contraseña ya quedó dentro de la base.
# Uso: scripts/preparar-ambientes.sh [staging|produccion]...   (sin argumentos, los dos)
# Lo corre un administrador una vez; el pipeline solo despliega los servicios.
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib/comun.sh
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl helm base64
exigir_contexto

ambientes=("$@")
[ ${#ambientes[@]} -gt 0 ] || ambientes=(staging produccion)

temporal=$(mktemp -d)
trap 'rm -rf "$temporal"' EXIT
umask 077

# secreto NAMESPACE NOMBRE USUARIO: crea el Secret con el usuario y una contraseña aleatoria, si no existe.
# Los valores van por archivos temporales, nunca por argumentos.
secreto() {
    local ns=$1 nombre=$2 usuario=$3
    if kubectl -n "$ns" get secret "$nombre" >/dev/null 2>&1; then
        echo "  $ns/$nombre ya existe: se conserva"
        return
    fi
    printf '%s' "$usuario" >"$temporal/usuario"
    # 18 bytes al azar dan 24 caracteres en base64, sin recortar
    head -c 18 /dev/urandom | base64 | tr '/+' '_-' | tr -d '\n' >"$temporal/contrasena"
    kubectl -n "$ns" create secret generic "$nombre" \
        --from-file="$temporal/usuario" --from-file="$temporal/contrasena" >/dev/null
    rm -f "$temporal/usuario" "$temporal/contrasena"
    echo "  $ns/$nombre creado"
}

for ns in "${ambientes[@]}"; do
    case $ns in
        staging | produccion) ;;
        *) echo "Ambiente desconocido: $ns (staging o produccion)" >&2; exit 2 ;;
    esac
    echo "Ambiente $ns"
    secreto "$ns" postgres-admin postgres
    secreto "$ns" inventario-bd inventario
    secreto "$ns" pagos-bd pagos
    helm upgrade --install base-datos "$P5_DIR/helm/base-datos" -n "$ns" --wait --timeout 5m
    kubectl -n "$ns" get pods -l app.kubernetes.io/name=postgres
done
