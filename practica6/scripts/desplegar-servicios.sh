#!/usr/bin/env bash
# Carga las imágenes en el nodo y despliega los datos (Apicurio, Redis, PostgreSQL) y los servicios.
# Uso: scripts/desplegar-servicios.sh [pagos] [ordenes] [inventario]   (sin argumentos, los tres)
# Antes hay que construir las imágenes con scripts/construir-imagenes.sh. Repetirlo es seguro
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere docker kubectl curl jq base64
exigir_contexto

[ $# -gt 0 ] || set -- pagos inventario ordenes
validar_servicios "$@"
for s in "$@"; do
    docker image inspect "ticketera/$s:p6" >/dev/null 2>&1 ||
        falla "Falta la imagen ticketera/$s:p6: correr scripts/construir-imagenes.sh $s" 2
done
temporal=$(mktemp -d)
trap 'cerrar_reenvios; rm -rf "$temporal"' EXIT

# registrar SUBJECT ARCHIVO: registra la primera versión de un esquema si el subject está vacío
registrar() {
    local url="http://127.0.0.1:$puerto_local/apis/ccompat/v7/subjects/$1/versions"
    if curl -fsS --max-time 30 "$url" -o "$temporal/r" 2>/dev/null && jq -e 'length > 0' "$temporal/r" >/dev/null; then
        echo "Esquema ya registrado: $1"
        return
    fi
    jq -Rs '{schema: .}' <"$P6_DIR/schemas/$2" |
        curl -fsS --max-time 30 -H 'Content-Type: application/vnd.schemaregistry.v1+json' --data-binary @- "$url" \
            >/dev/null || falla "No se pudo registrar $1"
    echo "Esquema registrado: $1 ($2)"
}

# secreto_inventario: contraseña aleatoria; si el Secret existe se conserva, porque ya quedó dentro de la base
secreto_inventario() {
    kubectl -n ticketera get secret inventario-bd >/dev/null 2>&1 && return
    (
        umask 077
        printf inventario >"$temporal/usuario"
        head -c 18 /dev/urandom | base64 | tr '/+' '_-' | tr -d '\n' >"$temporal/contrasena"
    )
    kubectl -n ticketera create secret generic inventario-bd \
        --from-file="$temporal/usuario" --from-file="$temporal/contrasena"
}

for s in "$@"; do cargar_imagen "ticketera/$s:p6"; done

kubectl apply -f "$P6_DIR/infra/apps/configuracion.yaml" -f "$P6_DIR/infra/datos/apicurio-registry.yaml" \
    -f "$P6_DIR/infra/datos/redis.yaml"
kubectl -n ticketera rollout status deploy/apicurio-registry deploy/redis --timeout=300s
# Tras arrancar un nodo detenido, el rollout parece completo antes de que el pod vuelva: se le pregunta al Registry
for i in $(seq 60); do
    kubectl get --raw /api/v1/namespaces/ticketera/services/apicurio-registry:http/proxy/apis/ccompat/v7/subjects \
        >/dev/null 2>&1 && break
    [ "$i" -lt 60 ] || falla "Apicurio no responde: kubectl -n ticketera logs deploy/apicurio-registry"
    sleep 3
done
reenviar ticketera apicurio-registry 8080
registrar ordenes.creadas-value OrdenCreada-v1.avsc
registrar pagos.procesados-value PagoProcesado.avsc
registrar ordenes.dlq-value OrdenDLQ.avsc
cerrar_reenvios

for s in "$@"; do
    if [ "$s" = inventario ]; then
        secreto_inventario
        kubectl apply -f "$P6_DIR/infra/datos/postgres.yaml"
        kubectl -n ticketera rollout status deploy/postgres --timeout=300s
    fi
    kubectl apply -f "$P6_DIR/infra/apps/$s.yaml"
    # La etiqueta de la imagen no cambia: sin reinicio, el pod seguiría con la imagen anterior
    kubectl -n ticketera rollout restart "deploy/$s"
    kubectl -n ticketera rollout status "deploy/$s" --timeout=300s
done
kubectl -n ticketera get pods
