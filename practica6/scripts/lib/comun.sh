# Funciones comunes de los scripts de la práctica 6. Se carga con: . "$(dirname "$0")/lib/comun.sh"
# shellcheck shell=bash

# Raíz de practica6
P6_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
P6_CLUSTER=ticketera-p6
# Kubeconfig propio: los scripts nunca usan ~/.kube/config ni el clúster de otra práctica
export KUBECONFIG=${KUBECONFIG_P6:-$HOME/.kube/ticketera-p6.yaml}

# Versiones de los charts que instala este paquete
# shellcheck disable=SC2034
{
    CHART_STRIMZI=1.3.1
    # Jaeger 2.20.0: desde la 2.21 Jaeger ya no atiende /api/services, y el datasource de Grafana falla con 404
    CHART_JAEGER=4.13.1
    CHART_COLLECTOR=0.185.0
    # Prometheus v3.17.0, Alertmanager v0.35.1 y el chart de Grafana 15.5.2
    CHART_KUBE_PROMETHEUS_STACK=96.9.3
}

falla() {
    echo "$1" >&2
    exit "${2:-1}"
}

# requiere HERRAMIENTA...: sale con 2 si falta alguna
requiere() {
    local herramienta
    for herramienta in "$@"; do
        command -v "$herramienta" >/dev/null || falla "Falta $herramienta" 2
    done
}

# exigir_contexto: evita operar sobre otro clúster
exigir_contexto() {
    local actual
    actual=$(kubectl config current-context 2>/dev/null || true)
    [ "$actual" = "kind-$P6_CLUSTER" ] ||
        falla "El contexto es '$actual' y se esperaba kind-$P6_CLUSTER (KUBECONFIG=$KUBECONFIG)" 2
}

# validar_servicios NOMBRE...: solo acepta los tres servicios de la práctica
validar_servicios() {
    local s
    for s in "$@"; do
        case $s in ordenes | inventario | pagos) ;; *) falla "Servicio desconocido: $s" 2 ;; esac
    done
}

# cargar_imagen IMAGEN: copia una imagen de Docker al nodo de kind. No usa "kind load docker-image" porque falla
# con las imágenes multiplataforma del almacén de containerd de Docker
cargar_imagen() {
    docker save "$1" | docker exec -i "$P6_CLUSTER-control-plane" ctr -n k8s.io images import - >/dev/null ||
        falla "No se pudo cargar $1 en el clúster"
    echo "Imagen en el nodo: $1"
}

# aplicar_monitores: crea los ServiceMonitor de infra/monitoreo si el operador de Prometheus ya está instalado
aplicar_monitores() {
    if kubectl get crd servicemonitors.monitoring.coreos.com >/dev/null 2>&1; then
        kubectl apply -f "$P6_DIR/infra/monitoreo/"
    else
        echo "Aviso: falta kube-prometheus-stack; al instalarlo: kubectl apply -f infra/monitoreo/" >&2
    fi
}

# reenviar NAMESPACE SERVICIO PUERTO: abre un port-forward en un puerto local libre y lo deja en puerto_local
reenvios=()
reenviar() {
    local salida
    salida=$(mktemp)
    kubectl -n "$1" port-forward --address 127.0.0.1 "svc/$2" ":$3" >"$salida" 2>&1 &
    reenvios+=("$!")
    puerto_local=""
    for _ in $(seq 100); do
        puerto_local=$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$salida")
        [ -n "$puerto_local" ] && break
        kill -0 "${reenvios[-1]}" 2>/dev/null || break
        sleep 0.2
    done
    [ -n "$puerto_local" ] || falla "No se pudo abrir el port-forward a $1/$2: $(cat "$salida")"
    rm -f "$salida"
}

cerrar_reenvios() {
    local pid
    for pid in "${reenvios[@]}"; do kill "$pid" 2>/dev/null || true; done
    reenvios=()
}

# emitir ARGUMENTOS...: publica compras sintéticas desde el pod de Pagos; imprime una línea JSON por compra.
# El destino de sus trazas es fijo: sigue sano aunque se rompa el endpoint de Pagos
emitir() {
    kubectl -n ticketera exec deploy/pagos -c pagos -- /app/emisor -otlp http://otel-collector.observability:4317 "$@"
}
