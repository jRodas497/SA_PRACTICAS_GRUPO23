#!/usr/bin/env bash
# Instala kube-prometheus-stack (Prometheus, Alertmanager y Grafana) en observability, con los ServiceMonitor, las
# reglas de la ticketera y la configuración de Alertmanager para el canal elegido.
#   scripts/instalar-metricas.sh                    instala o actualiza
#   scripts/instalar-metricas.sh comprobar          solo revisa las variables; levantar.sh lo corre antes de empezar
#   scripts/instalar-metricas.sh renderizar DIR     escribe en DIR la configuración de Alertmanager y el
#                                                   PrometheusRule, sin tocar el clúster
# Variables (del entorno o de practica6/.env, ver .env.example): GRAFANA_ADMIN_PASSWORD es obligatoria;
# GRAFANA_ADMIN_USER, GRAFANA_URL y CANAL_ALERTAS (discord, telegram o correo) con sus datos son opcionales
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"

NS=observability
RELEASE=kube-prometheus-stack
REPO=https://prometheus-community.github.io/helm-charts
PROM_DIR=$P6_DIR/observabilidad/prometheus
AM_DIR=$P6_DIR/observabilidad/alertmanager
# Nombres que esperan el chart, el operador y scripts/datasources.sh
SECRETO_GRAFANA=$RELEASE-grafana
SECRETO_CONFIG=alertmanager-$RELEASE-alertmanager
SECRETO_CANAL=alertmanager-ticketera-canal

# cargar_env: toma practica6/.env sin pisar lo que ya viene del entorno
cargar_env() {
    local archivo=$P6_DIR/.env linea nombre valor
    [ -f "$archivo" ] || return 0
    while IFS= read -r linea || [ -n "$linea" ]; do
        linea=${linea%$'\r'}
        case $linea in '' | '#'*) continue ;; esac
        nombre=${linea%%=*}
        [[ $nombre =~ ^[A-Z_][A-Z0-9_]*$ ]] || continue
        [ -z "${!nombre+x}" ] || continue
        valor=${linea#*=}
        if [[ $valor =~ ^\"(.*)\"$ || $valor =~ ^\'(.*)\'$ ]]; then valor=${BASH_REMATCH[1]}; fi
        export "$nombre=$valor"
    done <"$archivo"
}

# exigir VARIABLE...: falla si alguna está vacía
exigir() {
    local v
    for v in "$@"; do
        [ -n "${!v:-}" ] || falla "Falta $v para CANAL_ALERTAS=$CANAL_ALERTAS (ver practica6/.env.example)" 2
    done
}

# sin_comillas VARIABLE...: los valores que van dentro del YAML no pueden cortar la cadena
sin_comillas() {
    local v
    for v in "$@"; do
        [[ ${!v} != *"'"* && ${!v} != *$'\n'* ]] || falla "$v no puede tener comillas simples ni saltos de línea" 2
    done
}

# comprobar: valida las variables antes de tocar nada
comprobar() {
    [ -n "${GRAFANA_ADMIN_PASSWORD:-}" ] ||
        falla "Falta GRAFANA_ADMIN_PASSWORD: definirla en el entorno o en practica6/.env (ver .env.example)" 2
    [[ $GRAFANA_URL =~ ^https?://[^[:space:]{}\']+$ ]] || falla "GRAFANA_URL no es una URL válida: $GRAFANA_URL" 2
    case $CANAL_ALERTAS in
        '') echo "Aviso: CANAL_ALERTAS está vacío; Alertmanager se instala, pero no envía notificaciones" >&2 ;;
        discord) exigir DISCORD_WEBHOOK_URL ;;
        telegram)
            exigir TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID
            [[ $TELEGRAM_CHAT_ID =~ ^-?[0-9]+$ ]] || falla "TELEGRAM_CHAT_ID debe ser un número, como -1001234567890" 2
            ;;
        correo)
            exigir CORREO_PARA CORREO_DESDE CORREO_SMARTHOST CORREO_USUARIO CORREO_CONTRASENA
            sin_comillas CORREO_PARA CORREO_DESDE CORREO_SMARTHOST CORREO_USUARIO
            [[ $CORREO_SMARTHOST =~ :[0-9]+$ ]] || falla "CORREO_SMARTHOST lleva el puerto, como smtp.gmail.com:587" 2
            ;;
        *) falla "CANAL_ALERTAS debe ser discord, telegram o correo, no '$CANAL_ALERTAS'" 2 ;;
    esac
}

# renderizar DIR: escribe alertmanager.yaml, ticketera.tmpl y grafana-url.tmpl; los datos no secretos van en el YAML
renderizar() {
    local destino=$1 contenido nombre
    contenido=$(<"$AM_DIR/${CANAL_ALERTAS:-sin-canal}.yaml")
    for nombre in TELEGRAM_CHAT_ID CORREO_PARA CORREO_DESDE CORREO_SMARTHOST CORREO_USUARIO; do
        contenido=${contenido//"\${$nombre}"/"${!nombre:-}"}
    done
    printf '%s\n' "$contenido" >"$destino/alertmanager.yaml"
    cp "$AM_DIR/ticketera.tmpl" "$destino/ticketera.tmpl"
    printf '{{ define "ticketera.grafana_url" }}%s{{ end }}\n' "${GRAFANA_URL%/}" >"$destino/grafana-url.tmpl"
}

# credenciales DIR: deja en DIR un archivo por credencial del canal, con el nombre que leen las plantillas
credenciales() {
    case $CANAL_ALERTAS in
        discord) printf '%s' "$DISCORD_WEBHOOK_URL" >"$1/webhook_url" ;;
        telegram) printf '%s' "$TELEGRAM_BOT_TOKEN" >"$1/bot_token" ;;
        correo) printf '%s' "$CORREO_CONTRASENA" >"$1/password" ;;
    esac
}

# aplicar_secreto NOMBRE DIR: crea o actualiza un Secret con los archivos de DIR. Lleva resource-policy keep para que
# Helm no lo borre si antes lo había creado el chart
aplicar_secreto() {
    local archivos=()
    [ -z "$(ls -A "$2")" ] || archivos=(--from-file="$2")
    kubectl -n "$NS" create secret generic "$1" "${archivos[@]}" --dry-run=client -o yaml |
        kubectl annotate --local -f - helm.sh/resource-policy=keep -o yaml |
        kubectl label --local -f - app.kubernetes.io/part-of=ticketera -o yaml |
        kubectl apply --server-side --force-conflicts --field-manager=instalar-metricas -f - >/dev/null
}

# regla_prometheus: envuelve reglas.yaml en el PrometheusRule que busca el operador
regla_prometheus() {
    cat <<EOF
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: ticketera
  namespace: $NS
  labels:
    release: $RELEASE
    app.kubernetes.io/part-of: ticketera
spec:
EOF
    sed 's/^/  /' "$PROM_DIR/reglas.yaml"
}

cargar_env
GRAFANA_URL=${GRAFANA_URL:-http://localhost:3000}
CANAL_ALERTAS=${CANAL_ALERTAS:-}

case ${1:-} in
    comprobar)
        comprobar
        exit 0
        ;;
    renderizar)
        [ -d "${2:-}" ] || falla "Uso: scripts/instalar-metricas.sh renderizar DIR" 2
        comprobar
        renderizar "$2"
        regla_prometheus >"$2/prometheusrule.yaml"
        exit 0
        ;;
    '') ;;
    *) falla "Uso: scripts/instalar-metricas.sh [comprobar | renderizar DIR]" 2 ;;
esac

comprobar
requiere kubectl helm
exigir_contexto

trabajo=$(mktemp -d)
trap 'rm -rf "$trabajo"' EXIT
umask 077
mkdir "$trabajo/grafana" "$trabajo/config" "$trabajo/canal"

echo "== Secret de Grafana ($SECRETO_GRAFANA)"
printf '%s' "${GRAFANA_ADMIN_USER:-admin}" >"$trabajo/grafana/admin-user"
printf '%s' "$GRAFANA_ADMIN_PASSWORD" >"$trabajo/grafana/admin-password"
anterior=$(kubectl -n "$NS" get secret "$SECRETO_GRAFANA" -o jsonpath='{.data.admin-user}:{.data.admin-password}' 2>/dev/null || true)
nuevo="$(base64 -w0 <"$trabajo/grafana/admin-user"):$(base64 -w0 <"$trabajo/grafana/admin-password")"
aplicar_secreto "$SECRETO_GRAFANA" "$trabajo/grafana"

echo "== Configuración de Alertmanager (canal: ${CANAL_ALERTAS:-ninguno})"
renderizar "$trabajo/config"
credenciales "$trabajo/canal"
aplicar_secreto "$SECRETO_CANAL" "$trabajo/canal"
aplicar_secreto "$SECRETO_CONFIG" "$trabajo/config"

echo "== kube-prometheus-stack (chart $CHART_KUBE_PROMETHEUS_STACK)"
# Primero los values de Prometheus y Alertmanager, después los de Grafana, que no se tocan aquí
helm upgrade --install "$RELEASE" kube-prometheus-stack --repo "$REPO" --version "$CHART_KUBE_PROMETHEUS_STACK" \
    -n "$NS" --create-namespace \
    -f "$PROM_DIR/values-kube-prometheus-stack.yaml" \
    -f "$P6_DIR/observabilidad/grafana/values-kube-prometheus-stack.yaml" \
    --wait --timeout 10m

if [ -n "$anterior" ] && [ "$anterior" != "$nuevo" ] && [ "$anterior" != ":" ]; then
    echo "== Cambió el usuario o la contraseña de Grafana: reinicio de Grafana"
    kubectl -n "$NS" rollout restart "deploy/$RELEASE-grafana"
    kubectl -n "$NS" rollout status "deploy/$RELEASE-grafana" --timeout 5m
fi

echo "== ServiceMonitor y reglas"
kubectl apply -f "$P6_DIR/infra/monitoreo/"
kubectl apply -f "$PROM_DIR/servicemonitors.yaml"
regla_prometheus | kubectl apply -f -

kubectl -n "$NS" get pods
[ -n "$CANAL_ALERTAS" ] || echo "Aviso: sin CANAL_ALERTAS las alertas solo se ven en Alertmanager y en Grafana" >&2
