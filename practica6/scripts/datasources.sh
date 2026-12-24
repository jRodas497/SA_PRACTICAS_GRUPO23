#!/usr/bin/env bash
# Revisa, quita y recupera los datasources de Grafana del ensayo "fuente de datos borrada".
#
# Uso:
#   scripts/datasources.sh estado            cada UID esperado: si existe y si su prueba de conexión pasa
#   scripts/datasources.sh quitar [UID]      quita ese datasource del ConfigMap, o el ConfigMap entero sin UID
#   scripts/datasources.sh restaurar         vuelve a aplicar observabilidad/grafana/datasources.yaml desde Git
#
# Los datasources son provisionados: Grafana no deja borrarlos ni editarlos desde la interfaz o la API (403).
# Desaparecen cuando alguien quita su entrada del ConfigMap (prune: true) o borra el ConfigMap; el sidecar
# recarga Grafana en unos segundos. Grafana del kube-prometheus-stack con release kube-prometheus-stack
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl curl jq
exigir_contexto

ARCHIVO=$P6_DIR/observabilidad/grafana/datasources.yaml
CM=grafana-datasources-ticketera
GRAFANA=kube-prometheus-stack-grafana
ESPERADOS=(prometheus loki jaeger alertmanager)
trap cerrar_reenvios EXIT

uso() { sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }

conectar() {
    local secreto
    secreto=$(kubectl -n observability get secret "$GRAFANA" -o json)
    usuario=$(jq -r '.data["admin-user"] | @base64d' <<<"$secreto")
    contrasena=$(jq -r '.data["admin-password"] | @base64d' <<<"$secreto")
    reenviar observability "$GRAFANA" 80
}

api() { curl -s -u "$usuario:$contrasena" --max-time 20 "http://127.0.0.1:$puerto_local$1"; }

# probar UID: la misma prueba que el botón "Save & test"
probar() {
    local r
    if [ "$1" = alertmanager ]; then
        # El de Alertmanager no tiene prueba en el servidor de Grafana: se le pide su estado a través del proxy
        r=$(api "/api/datasources/proxy/uid/$1/api/v2/status")
        jq -er '"OK Alertmanager \(.versionInfo.version)"' <<<"$r" 2>/dev/null || echo "ERROR $r"
    else
        r=$(api "/api/datasources/uid/$1/health")
        jq -er '"\(.status) \(.message)"' <<<"$r" 2>/dev/null || echo "ERROR $r"
    fi
}

# faltantes: imprime los UID esperados que Grafana no tiene
faltantes() {
    local uid
    for uid in "${ESPERADOS[@]}"; do
        api "/api/datasources/uid/$uid" | jq -e '.uid' >/dev/null || echo "$uid"
    done
}

case ${1:-} in
    estado)
        [ $# -eq 1 ] || uso
        conectar
        for uid in "${ESPERADOS[@]}"; do
            if api "/api/datasources/uid/$uid" | jq -e '.uid' >/dev/null; then
                echo "$uid: existe; prueba: $(probar "$uid")"
            else
                echo "$uid: NO EXISTE"
            fi
        done
        ;;
    quitar)
        [ $# -le 2 ] || uso
        if [ $# -eq 1 ]; then
            kubectl -n observability delete configmap "$CM"
        else
            printf '%s\n' "${ESPERADOS[@]}" | grep -qx -- "$2" || falla "UID desconocido: $2 (son ${ESPERADOS[*]})" 2
            # Borra la entrada "- name: ..." cuyo uid es $2, hasta la siguiente entrada
            kubectl -n observability get configmap "$CM" -o json | jq --arg uid "$2" '
                .data["datasources.yaml"] |= (split("\n") | reduce .[] as $l ({salida: [], entrada: [], borrar: false};
                    if ($l | test("^  - name: ")) then
                        (if .borrar then . else .salida += .entrada end) | .entrada = [$l] | .borrar = false
                    elif (.entrada | length) > 0 then
                        .entrada += [$l] | (if ($l | test("^\\s+uid: " + $uid + "$")) then .borrar = true else . end)
                    else .salida += [$l] end)
                    | (if .borrar then .salida else .salida + .entrada end) | join("\n"))' |
                kubectl replace -f -
        fi
        echo "El sidecar recarga Grafana en unos segundos; revisar con: scripts/datasources.sh estado"
        ;;
    restaurar)
        [ $# -eq 1 ] || uso
        kubectl apply -f "$ARCHIVO"
        conectar
        for _ in $(seq 60); do
            [ -z "$(faltantes)" ] && break
            sleep 2
        done
        falta=$(faltantes)
        [ -z "$falta" ] || falla "Siguen faltando: $falta (revisar los logs del sidecar: kubectl -n observability logs deploy/$GRAFANA -c grafana-sc-datasources)"
        echo "Datasources restaurados: ${ESPERADOS[*]}"
        ;;
    *) uso ;;
esac
