#!/usr/bin/env bash
# Comprueba en Jaeger que una compra es UNA sola traza.
#
# Uso:
#   scripts/probar-traza.sh                            compra sintética: emisor-sintetico y pagos
#   scripts/probar-traza.sh TRACE_ID [SERVICIO...]     compra real: por defecto exige ordenes, inventario y pagos
#
# Sale con 0 solo si la traza tiene todos los servicios y ningún span quedó huérfano. El trace_id de una compra
# real sale del log de Órdenes
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl curl jq
exigir_contexto
trap cerrar_reenvios EXIT

if [ $# -eq 0 ]; then
    traza=$(emitir -n 1 2>/dev/null | jq -r .trace_id)
    esperados=(emisor-sintetico pagos)
else
    traza=$1
    shift
    esperados=("$@")
    [ ${#esperados[@]} -gt 0 ] || esperados=(ordenes inventario pagos)
fi
[[ $traza =~ ^[0-9a-f]{32}$ ]] || falla "trace_id inválido: '$traza'" 2
echo "Traza $traza; servicios esperados: ${esperados[*]}"

reenviar observability jaeger 16686
faltan=''
for _ in $(seq 20); do
    datos=$(curl -sS --max-time 10 "http://127.0.0.1:$puerto_local/api/traces/$traza" || echo '{}')
    faltan=$(jq -r --args '$ARGS.positional - [.data[0].processes[]?.serviceName] | join(" ")' "${esperados[@]}" <<<"$datos")
    [ -z "$faltan" ] && break
    sleep 1.5
done

# Un span por línea, en orden de inicio: servicio, operación, duración y si terminó con error
jq -r '.data[0] // empty | .processes as $p | .spans | sort_by(.startTime)[]
    | [$p[.processID].serviceName, .operationName, "\(.duration / 1000) ms",
       (if any(.tags[]?; .key == "error" and .value == true) then "ERROR" else "" end)] | @tsv' <<<"$datos"
[ -z "$faltan" ] || falla "La traza está incompleta: falta $faltan"

huerfanos=$(jq '.data[0].spans | [.[].spanID] as $ids
    | [.[] | .references[]? | select(.spanID as $s | $ids | index($s) | not)] | length' <<<"$datos")
[ "$huerfanos" -eq 0 ] || falla "$huerfanos spans apuntan a un padre que no llegó a Jaeger"
echo "Correcto: una sola traza con ${esperados[*]}"
