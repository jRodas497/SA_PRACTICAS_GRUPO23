#!/usr/bin/env bash
# Evolución de esquema (T14): demuestra en el clúster que el productor pasa de OrdenCreada v1 a v2 sin detener
# al consumidor, que sigue leyendo con v1, y que el Registry rechaza un cambio incompatible.
#
# Uso: scripts/schema-evolution.sh [--sin-consumidor]
#
# Pasos; se detiene en la primera comprobación que falle:
#   1. La compatibilidad efectiva de ordenes.creadas-value es BACKWARD.
#   2. v1 está registrado (si no, lo registra) y el productor, con ORDEN_ESQUEMA_VERSION=1, publica una orden
#      cuyo mensaje lleva el id de v1 en los bytes 1 a 4.
#   3. v2 es compatible con la última versión y se registra.
#   4. El productor pasa a ORDEN_ESQUEMA_VERSION=2 y publica otra orden, ahora con el id de v2.
#   5. El consumidor procesó las dos órdenes (PagoProcesado y nada en la DLQ) con el mismo pod y sin
#      reinicios. Con --sin-consumidor este paso queda pendiente.
#   6. El esquema incompatible (monto string) recibe 409 y la última versión no cambia.
#
# El productor queda escribiendo v2. Sale con 0 si todo se cumplió, con 1 si una comprobación falló y con 2
# si falta algo para empezar. Las respuestas crudas y el log quedan en EVIDENCIA_DIR.
#
# Variables (los valores por defecto son los de docs/config-p3.md):
#   KUBE_CONTEXT             contexto de kubectl; por defecto el actual. Solo acepta contextos kind-*
#   NAMESPACE                ticketera-p3
#   KAFKA_CLUSTER            ticketera (recurso Kafka; sirve para encontrar el pod del broker)
#   TOPICO_ORDENES_CREADAS   ordenes.creadas
#   TOPICO_PAGOS_PROCESADOS  pagos.procesados
#   TOPICO_ORDENES_DLQ       ordenes.dlq
#   LIMITE_SEGUNDOS          120 (espera máxima del PagoProcesado de cada orden)
#   EVIDENCIA_DIR            evidence/schema-evolution/<fecha-hora>
set -euo pipefail

raiz="$(cd "$(dirname "$0")/.." && pwd)"
source "$raiz/scripts/lib/comun.sh"
source "$raiz/scripts/lib/registry.sh"
source "$raiz/scripts/lib/kafka.sh"

NAMESPACE="${NAMESPACE:-ticketera-p3}"
TOPICO_ORDENES_CREADAS="${TOPICO_ORDENES_CREADAS:-ordenes.creadas}"
TOPICO_PAGOS_PROCESADOS="${TOPICO_PAGOS_PROCESADOS:-pagos.procesados}"
TOPICO_ORDENES_DLQ="${TOPICO_ORDENES_DLQ:-ordenes.dlq}"
LIMITE_SEGUNDOS="${LIMITE_SEGUNDOS:-120}"
marca="$(date +%Y%m%d-%H%M%S)"
evid="${EVIDENCIA_DIR:-$raiz/evidence/schema-evolution/$marca}"
subject="$TOPICO_ORDENES_CREADAS-value"
productor=productor-ordenes

case "$*" in
  "") con_consumidor=1 ;;
  --sin-consumidor) con_consumidor=0 ;;
  -h | --ayuda) sed -n '5p' "$0" | sed 's/^# //'; exit 0 ;;
  *) falla "opción desconocida: $*. Uso: scripts/schema-evolution.sh [--sin-consumidor]" ;;
esac
[[ "$LIMITE_SEGUNDOS" =~ ^[0-9]+$ ]] || falla "LIMITE_SEGUNDOS debe ser un número de segundos"

# Preflight: todo lo que hace falta existe antes de cambiar algo
requiere kubectl curl jq grpcurl od
preflight_kind
k get deployment "$productor" >/dev/null || falla "No existe el Deployment $productor en $NAMESPACE"
buscar_broker
foto_consumidor() {
  k get pods -l app.kubernetes.io/name=consumidor-pagos \
    -o jsonpath='{range .items[*]}{.metadata.name} {.metadata.uid} {.status.containerStatuses[0].restartCount}{"\n"}{end}'
}
if ((con_consumidor)); then
  consumidor_antes="$(foto_consumidor)" || falla "No se pudieron listar los pods de consumidor-pagos"
  [[ -n "$consumidor_antes" && "$consumidor_antes" != *$'\n'* ]] || falla "Se esperaba un pod de consumidor-pagos \
y hay $(grep -c . <<<"$consumidor_antes" || true). Para probar sin consumidor: --sin-consumidor"
fi

mkdir -p "$evid"
exec > >(tee -a "$evid/ejecucion.log") 2>&1
trap cerrar_reenvios EXIT
CONSOLA_LOG="$evid/kafka-consola.log"
printf 'Fecha: %s\nContexto: %s\nNamespace: %s\nCommit: %s\nBroker: %s\n' "$(date -u +%FT%TZ)" "$contexto" \
  "$NAMESPACE" "$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null || echo desconocido)" "$broker" >"$evid/contexto.txt"
k get pods -o wide >"$evid/pods-inicio.txt" 2>&1 || true
if ((con_consumidor)); then echo "$consumidor_antes" >"$evid/consumidor-antes.txt"; fi

paso() { printf '\n== %s\n' "$1"; }
ok() { echo "[OK] $1" | tee -a "$evid/resumen.txt"; }
mal() {
  echo "[FALLA] $1" | tee -a "$evid/resumen.txt"
  echo "Evidencia: $evid"
  exit 1
}

# esperar_cobro ORDEN ETIQUETA: espera el PagoProcesado de la orden y falla si la orden llegó a la DLQ. Los
# eventos van en Avro binario, pero un string viaja como UTF-8, así que el ordenId se busca como texto
esperar_cobro() {
  local fin=$((SECONDS + LIMITE_SEGUNDOS)) pagos dlq
  while :; do
    pagos="$(consola --topic "$TOPICO_PAGOS_PROCESADOS" --from-beginning --timeout-ms 5000 | grep -a -c -F "$1" || true)"
    dlq="$(consola --topic "$TOPICO_ORDENES_DLQ" --from-beginning --timeout-ms 5000 | grep -a -c -F "$1" || true)"
    ((pagos + dlq == 0)) || break
    ((SECONDS < fin)) || mal "Pasaron $LIMITE_SEGUNDOS s sin PagoProcesado ni DLQ para la orden $2 ($1)"
  done
  echo "$2 $1 pagos=$pagos dlq=$dlq" >>"$evid/cobros.txt"
  ((dlq == 0)) || mal "La orden $2 ($1) llegó a $TOPICO_ORDENES_DLQ: el consumidor no pudo procesarla"
  ok "El consumidor procesó el evento $2: $pagos PagoProcesado con la orden $1 y nada en $TOPICO_ORDENES_DLQ"
}

# publicar VERSIÓN ID_ESPERADO: pone al productor a escribir con esa versión, llama a CrearOrden y lee de Kafka
# el mensaje que quedó en la partición y el offset de la respuesta, para ver qué id de esquema lleva
publicar() {
  local v="$1" r="$evid/orden-v$1.json" orden particion offset escrita id
  k set env "deployment/$productor" "ORDEN_ESQUEMA_VERSION=$v"
  k rollout status "deployment/$productor" --timeout=180s || mal "El productor no terminó de desplegarse con v$v"
  reenviar "$productor" 50051
  jq -n --arg clave "evolucion-v$v-$marca" --arg v "$v" '{evento_id: "EVT-EVOLUCION", asiento: "NORTE-F01-01",
    monto: 35000, moneda: "GTQ", idempotency_key: $clave} + if $v == "2" then {metodo_pago: "TARJETA"} else {} end' |
    grpcurl -plaintext -emit-defaults -max-time 30 -import-path "$raiz/proto" -proto orden.proto -d @ \
      "127.0.0.1:$puerto_local" ticketera.v1.OrdenesService/CrearOrden >"$r" 2>&1 ||
    mal "CrearOrden con v$v falló: $(tr '\n' ' ' <"$r")"
  kill "${reenvios[-1]}" 2>/dev/null || true
  orden="$(jq -r .ordenId "$r")"
  particion="$(jq -r '.particion // 0' "$r")"
  offset="$(jq -r '.offset // 0' "$r")"
  escrita="$(jq -r '.versionEsquema // 0' "$r")"
  [[ "$escrita" == "$v" ]] || mal "El productor escribió la orden con la versión $escrita, no con la $v"
  consola --topic "$TOPICO_ORDENES_CREADAS" --partition "$particion" --offset "$offset" --max-messages 1 \
    --timeout-ms 30000 >"$evid/mensaje-v$v.bin" || true
  id="$(id_escritor "$evid/mensaje-v$v.bin")" ||
    mal "El mensaje v$v ($TOPICO_ORDENES_CREADAS-$particion, offset $offset) no empieza con 0 + id de esquema"
  echo "Bytes 0 a 4: $(od -An -tx1 -N5 "$evid/mensaje-v$v.bin" | xargs) -> id de esquema $id" >"$evid/cabecera-v$v.txt"
  ((id == $2)) || mal "El mensaje v$v lleva el id de esquema $id y se esperaba $2"
  ok "Evento v$v: orden $orden en $TOPICO_ORDENES_CREADAS-$particion, offset $offset, escrito con el esquema id $id"
  if ((con_consumidor)); then esperar_cobro "$orden" "v$v"; fi
}

paso "1. Regla de compatibilidad de $subject"
abrir_registry
nivel="$(compatibilidad_efectiva "$subject" "$evid/registry-compatibilidad.json")"
[[ "$nivel" == BACKWARD ]] ||
  mal "La compatibilidad efectiva de $subject es ${nivel:-desconocida}, no BACKWARD; la fija la instalación"
ok "Compatibilidad efectiva de $subject: BACKWARD"

paso "2. OrdenCreada v1 y una orden escrita con v1"
codigo="$(registry POST "/subjects/$subject" "$evid/registry-v1.json" "$raiz/schemas/OrdenCreada-v1.avsc")"
estado_v1="ya estaba registrado"
if [[ "$codigo" == 404 ]]; then
  codigo="$(registry POST "/subjects/$subject/versions" "$evid/registry-v1.json" "$raiz/schemas/OrdenCreada-v1.avsc")"
  estado_v1="registrado ahora"
fi
id_v1="$(jq -r '.id // empty' "$evid/registry-v1.json" 2>/dev/null || true)"
[[ "$codigo" == 200 && -n "$id_v1" ]] || mal "No se pudo buscar ni registrar v1: HTTP $codigo $(cat "$evid/registry-v1.json")"
ok "OrdenCreada v1 en $subject con id $id_v1 ($estado_v1)"
publicar 1 "$id_v1"

paso "3. OrdenCreada v2 en el Registry"
codigo="$(registry POST "/compatibility/subjects/$subject/versions/latest" "$evid/registry-v2-compatibilidad.json" \
  "$raiz/schemas/OrdenCreada-v2.avsc")"
[[ "$codigo" == 200 && "$(jq -r .is_compatible "$evid/registry-v2-compatibilidad.json")" == true ]] ||
  mal "v2 no es compatible con la última versión de $subject: HTTP $codigo $(cat "$evid/registry-v2-compatibilidad.json")"
codigo="$(registry POST "/subjects/$subject/versions" "$evid/registry-v2.json" "$raiz/schemas/OrdenCreada-v2.avsc")"
id_v2="$(jq -r '.id // empty' "$evid/registry-v2.json" 2>/dev/null || true)"
[[ "$codigo" == 200 && -n "$id_v2" ]] || mal "No se pudo registrar v2: HTTP $codigo $(cat "$evid/registry-v2.json")"
ok "OrdenCreada v2 compatible con la última versión de $subject y registrado con id $id_v2"

paso "4. El productor pasa a v2 sin tocar al consumidor"
publicar 2 "$id_v2"

paso "5. El consumidor siguió corriendo"
if ((con_consumidor)); then
  consumidor_despues="$(foto_consumidor)" || mal "No se pudieron listar los pods de consumidor-pagos al final"
  echo "$consumidor_despues" >"$evid/consumidor-despues.txt"
  [[ "$consumidor_despues" == "$consumidor_antes" ]] || mal "El consumidor cambió durante la prueba (se reinició o \
es otro pod). Antes: '$consumidor_antes'. Después: '${consumidor_despues:-ninguno}'"
  read -r pod uid reinicios <<<"$consumidor_antes"
  ok "Mismo pod del consumidor durante toda la prueba: $pod (uid $uid), reinicios $reinicios → $reinicios"
else
  echo "[PENDIENTE] Consumidor no comprobado (--sin-consumidor): faltan sus PagoProcesado y ver que no se reinicie" |
    tee -a "$evid/resumen.txt"
fi

paso "6. Cambio incompatible: monto como string"
inc="$raiz/schemas/incompatible/OrdenCreada-monto-string.avsc"
codigo="$(registry POST "/compatibility/subjects/$subject/versions/latest" "$evid/registry-incompatible-compatibilidad.json" "$inc")"
[[ "$codigo" == 200 && "$(jq -r .is_compatible "$evid/registry-incompatible-compatibilidad.json")" == false ]] ||
  mal "El Registry no marcó el cambio como incompatible: HTTP $codigo $(cat "$evid/registry-incompatible-compatibilidad.json")"
codigo="$(registry POST "/subjects/$subject/versions" "$evid/registry-incompatible.json" "$inc")"
mensaje="$(jq -r '.message // empty' "$evid/registry-incompatible.json" 2>/dev/null || true)"
[[ "$codigo" == 409 ]] || mal "Registrar el esquema incompatible debía dar 409 y dio $codigo: ${mensaje:-sin mensaje}"
ok "El esquema incompatible fue rechazado: HTTP 409, ${mensaje##*diff types: }"
codigo="$(registry GET "/subjects/$subject/versions/latest" "$evid/registry-ultima.json")"
[[ "$codigo" == 200 && "$(jq -r .id "$evid/registry-ultima.json")" == "$id_v2" ]] ||
  mal "La última versión de $subject ya no es la de v2 (id $id_v2): $(cat "$evid/registry-ultima.json")"
ok "La última versión sigue siendo la $(jq -r .version "$evid/registry-ultima.json") (id $id_v2)"

k get pods -o wide >"$evid/pods-fin.txt" 2>&1 || true
printf '\nEl productor queda escribiendo v2. Para volver a v1:\n  kubectl --context %s -n %s set env deployment/%s ORDEN_ESQUEMA_VERSION=1\n' \
  "$contexto" "$NAMESPACE" "$productor"
echo "Evidencia: $evid"
