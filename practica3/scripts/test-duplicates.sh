#!/usr/bin/env bash
# Prueba de duplicados del consumidor de pagos (T23): publica el mismo OrdenCreada N veces, hace caer al
# consumidor a mitad del procesamiento, antes del commit del offset, y comprueba que la orden se cobró
# exactamente una vez.
#
# Uso: scripts/test-duplicates.sh [--veces 100] [--punto todos|antes-de-cobro|despues-de-cobro|antes-de-commit|ninguno] [--borrar-redis]
#
# Cada ronda usa una idempotencyKey nueva (dup-<punto>-<fecha-hora>) y sigue estos pasos:
#   1. Arma el failpoint PAGOS_FAILPOINT=<punto> para esa clave (kubectl set env; el pod se recrea).
#   2. Publica N veces el mismo evento con scripts/publish-duplicates.sh (Job con acks=all).
#   3. Espera "FAILPOINT alcanzado" en el log y comprueba que el offset de esa partición no avanzó.
#   4. Con --borrar-redis, borra pagos:idempotency:<clave>: el registro de cobros debe bastar.
#   5. Mata el pod con --grace-period=0 --force (como un SIGKILL) y espera al pod nuevo.
#   6. Espera a que el grupo pagos no tenga pendientes en ordenes.creadas y comprueba:
#      - el registro de cobros tiene exactamente 1 cobro para la clave, publicado;
#      - pagos.procesados tiene exactamente 1 PagoProcesado con clave ordenId, con el pagoId del registro;
#      - ordenes.dlq no tiene mensajes de la orden;
#      - Redis tiene pagos:idempotency:<clave> = COMPLETADO|<ordenId>|<huella> con TTL entre 1 y 86400 s;
#      - el offset confirmado pasó el último duplicado.
#   7. Desarma el failpoint.
# Con --punto todos (por defecto) corre las rondas antes-de-cobro, despues-de-cobro y antes-de-commit. Con
# --punto ninguno no hay caída: solo los N duplicados.
#
# Sale con 0 si todo se cumplió, con 1 si una comprobación falló y con 2 si falta algo para empezar. Al
# salir, siempre desarma el failpoint. La evidencia queda en EVIDENCIA_DIR.
#
# Variables (los valores por defecto son los de docs/config-p3.md):
#   KUBE_CONTEXT             contexto de kubectl; por defecto el actual. Solo acepta contextos kind-*
#   NAMESPACE                ticketera-p3
#   KAFKA_CLUSTER            ticketera
#   KAFKA_GROUP_ID           pagos
#   TOPICO_ORDENES_CREADAS   ordenes.creadas
#   TOPICO_PAGOS_PROCESADOS  pagos.procesados
#   TOPICO_ORDENES_DLQ       ordenes.dlq
#   LIMITE_SEGUNDOS          300 (espera máxima de cada paso)
#   EVIDENCIA_DIR            evidence/duplicates/<fecha-hora>
#   IMAGEN_PRODUCTOR         la de scripts/publish-duplicates.sh
#
# Destructivo dentro del namespace: reinicia el consumidor y borra una clave de Redis con --borrar-redis.
# Correr solo en el clúster kind de laboratorio.
set -euo pipefail

raiz="$(cd "$(dirname "$0")/.." && pwd)"
source "$raiz/scripts/lib/comun.sh"
source "$raiz/scripts/lib/kafka.sh"
source "$raiz/scripts/lib/pagos.sh"

NAMESPACE="${NAMESPACE:-ticketera-p3}"
LIMITE_SEGUNDOS="${LIMITE_SEGUNDOS:-300}"
marca="$(date +%Y%m%d-%H%M%S)"
evid="${EVIDENCIA_DIR:-$raiz/evidence/duplicates/$marca}"

veces=100
punto=todos
borrar_redis=0
uso() { sed -n '6p' "$0" | sed 's/^# //'; }
while (($#)); do
  case "$1" in
    -h | --ayuda) uso; exit 0 ;;
    --veces) (($# >= 2)) || falla "--veces: falta el valor"; veces="$2"; shift 2 ;;
    --punto) (($# >= 2)) || falla "--punto: falta el valor"; punto="$2"; shift 2 ;;
    --borrar-redis) borrar_redis=1; shift ;;
    *) falla "opción desconocida: $1
$(uso)" ;;
  esac
done
[[ "$veces" =~ ^[0-9]+$ ]] && ((veces >= 2 && veces <= 10000)) || falla "--veces debe ser un número entre 2 y 10000"
case "$punto" in
  todos) puntos=(antes-de-cobro despues-de-cobro antes-de-commit) ;;
  antes-de-cobro | despues-de-cobro | antes-de-commit | ninguno) puntos=("$punto") ;;
  *) falla "--punto debe ser todos, antes-de-cobro, despues-de-cobro, antes-de-commit o ninguno" ;;
esac
[[ "$LIMITE_SEGUNDOS" =~ ^[0-9]+$ ]] || falla "LIMITE_SEGUNDOS debe ser un número de segundos"

# Preflight: todo lo que hace falta existe antes de cambiar algo
requiere kubectl jq awk
preflight_kind
buscar_broker
preflight_consumidor

mkdir -p "$evid"
exec > >(tee -a "$evid/ejecucion.log") 2>&1
CONSOLA_LOG="$evid/kafka-consola.log"
printf 'Fecha: %s\nContexto: %s\nNamespace: %s\nCommit: %s\nBroker: %s\nVeces: %s\nPuntos: %s\nBorrar Redis: %s\n' \
  "$(date -u +%FT%TZ)" "$contexto" "$NAMESPACE" "$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null || echo desconocido)" \
  "$broker" "$veces" "${puntos[*]}" "$borrar_redis" >"$evid/contexto.txt"
k get pods -o wide >"$evid/pods-inicio.txt" 2>&1 || true

armado=0
terminar() {
  local codigo=$?
  if ((armado)); then
    echo "Desarmando el failpoint..."
    configurar_failpoint "" >/dev/null 2>&1 || echo "[AVISO] No se pudo desarmar el failpoint. Correr: kubectl \
--context $contexto -n $NAMESPACE set env deployment/$CONSUMIDOR PAGOS_FAILPOINT- PAGOS_FAILPOINT_CLAVE-"
  fi
  k get pods -o wide >"$evid/pods-fin.txt" 2>&1 || true
  echo "Evidencia: $evid"
  exit "$codigo"
}
trap terminar EXIT

paso() { printf '\n== %s\n' "$1"; }
ok() { echo "[OK] $1" | tee -a "$evid/resumen.txt" >&2; }
mal() {
  echo "[FALLA] $1" | tee -a "$evid/resumen.txt" >&2
  exit 1
}

ronda() {
  local p="$1" clave="dup-$1-$marca" dir="$evid/$1"
  local pod_inicial pod_nuevo orden particion inicial final confirmados actual n publicado pago pagos ids dlq valor ttl
  mkdir -p "$dir"
  echo "$clave" >"$dir/clave.txt"
  paso "Ronda $p: clave $clave, $veces publicaciones"

  if [[ "$p" != ninguno ]]; then
    armado=1
    configurar_failpoint "$p" "$clave" >"$dir/rollout-armar.txt" 2>&1 || mal "El consumidor no volvió con el failpoint $p"
    ok "[$p] Failpoint armado: PAGOS_FAILPOINT=$p PAGOS_FAILPOINT_CLAVE=$clave"
  fi
  pod_inicial="$(pod_consumidor)"
  [[ -n "$pod_inicial" ]] || mal "[$p] No hay pod del consumidor"
  grupo "$dir/grupo-antes.txt"

  bash "$raiz/scripts/publish-duplicates.sh" --veces "$veces" --idempotency-key "$clave" \
    >"$dir/publicacion.json" 2>"$dir/publicacion.log" || mal "[$p] La publicación falló: $(cat "$dir/publicacion.json")"
  orden="$(jq -r .ordenId "$dir/publicacion.json")"
  particion="$(jq -r .particion "$dir/publicacion.json")"
  inicial="$(jq -r .offsetInicial "$dir/publicacion.json")"
  final="$(jq -r .offsetFinal "$dir/publicacion.json")"
  confirmados="$(jq -r .confirmados "$dir/publicacion.json")"
  ((confirmados == veces)) || mal "[$p] Kafka confirmó $confirmados de $veces envíos"
  ok "[$p] $veces OrdenCreada iguales confirmados por Kafka: orden $orden en $TOPICO_ORDENES_CREADAS-$particion, offsets $inicial a $final"

  if [[ "$p" != ninguno ]]; then
    esperar_log "$pod_inicial" "FAILPOINT alcanzado" "$LIMITE_SEGUNDOS" ||
      mal "[$p] Pasaron $LIMITE_SEGUNDOS s sin 'FAILPOINT alcanzado' en el log de $pod_inicial"
    k logs "$pod_inicial" >"$dir/log-pod-caido.txt" 2>&1 || true
    grupo "$dir/grupo-en-failpoint.txt"
    actual="$(offset_confirmado "$dir/grupo-en-failpoint.txt" "$particion")"
    # "-" o vacío: el grupo nunca confirmó un offset en esa partición, que también vale
    if [[ "$actual" =~ ^[0-9]+$ ]] && ((actual > inicial)); then
      mal "[$p] El offset confirmado de la partición $particion es $actual y no debía pasar de $inicial"
    fi
    ok "[$p] Consumidor detenido en el failpoint sin commit: offset confirmado de $TOPICO_ORDENES_CREADAS-$particion = ${actual:--} (primer duplicado en $inicial)"

    if ((borrar_redis)); then
      redis_cli DEL "pagos:idempotency:$clave" >"$dir/redis-del.txt" 2>&1 || mal "[$p] No se pudo borrar la clave de Redis"
      ok "[$p] Borrada pagos:idempotency:$clave en Redis (DEL = $(tr -d '\r\n' <"$dir/redis-del.txt")): solo queda el registro de cobros"
    fi

    k delete pod "$pod_inicial" --grace-period=0 --force >"$dir/delete-pod.txt" 2>&1 || true
    ok "[$p] Pod $pod_inicial eliminado sin espera (como un SIGKILL): cae antes del commit"
    esperar_consumidor_listo "$LIMITE_SEGUNDOS" >"$dir/rollout-reinicio.txt" 2>&1 ||
      mal "[$p] El consumidor no volvió después de la caída"
    pod_nuevo="$(pod_consumidor)"
    [[ -n "$pod_nuevo" && "$pod_nuevo" != "$pod_inicial" ]] || mal "[$p] No apareció un pod nuevo del consumidor"
    ok "[$p] Pod nuevo $pod_nuevo listo; recibe otra vez los mensajes sin commit"
  fi

  esperar_lag_cero "$dir/grupo-despues.txt" "$LIMITE_SEGUNDOS" ||
    mal "[$p] El grupo $KAFKA_GROUP_ID sigue con mensajes pendientes después de $LIMITE_SEGUNDOS s (lag $(lag_total "$dir/grupo-despues.txt"))"
  actual="$(offset_confirmado "$dir/grupo-despues.txt" "$particion")"
  [[ "$actual" =~ ^[0-9]+$ ]] && ((actual > final)) ||
    mal "[$p] El offset confirmado de la partición $particion es $actual; debía pasar de $final"
  ok "[$p] Grupo $KAFKA_GROUP_ID sin pendientes: offset confirmado de $TOPICO_ORDENES_CREADAS-$particion = $actual"

  cobros_orden "$clave" "$dir/cobros-orden.json" || mal "[$p] No se pudo consultar el registro de cobros"
  n="$(jq -r .cobros "$dir/cobros-orden.json")"
  publicado="$(jq -r '.cobro.publicado // false' "$dir/cobros-orden.json")"
  pago="$(jq -r '.cobro.pagoId // empty' "$dir/cobros-orden.json")"
  [[ "$n" == 1 ]] || mal "[$p] El registro de cobros tiene $n cobros para $clave; debe tener exactamente 1"
  [[ "$publicado" == true ]] || mal "[$p] El cobro de $clave no está marcado como publicado"
  ok "[$p] Registro de cobros: exactamente 1 cobro para $clave (pagoId $pago, publicado)"
  if [[ "$p" != ninguno ]]; then
    jq -e --arg p "$p" '[.failpoints[].punto] | index($p) != null' "$dir/cobros-orden.json" >/dev/null ||
      mal "[$p] El registro de cobros no tiene anotado el failpoint $p"
  fi

  pagos="$(por_clave "$TOPICO_PAGOS_PROCESADOS" "$orden")"
  ids="$(pago_ids "$orden")"
  printf 'PagoProcesado con clave %s: %s\npagoId distintos:\n%s\n' "$orden" "$pagos" "$ids" >"$dir/pagos.txt"
  ((pagos == 1)) || mal "[$p] Hay $pagos PagoProcesado con clave $orden; debe haber 1"
  [[ "$ids" == "$pago" ]] || mal "[$p] El pagoId de pagos.procesados ($ids) no es el del registro ($pago)"
  ok "[$p] 1 PagoProcesado en $TOPICO_PAGOS_PROCESADOS con clave $orden y pagoId $pago"

  dlq="$(por_clave "$TOPICO_ORDENES_DLQ" "$orden")"
  echo "Mensajes en la DLQ con clave $orden: $dlq" >"$dir/dlq.txt"
  ((dlq == 0)) || mal "[$p] Hay $dlq mensajes de la orden en $TOPICO_ORDENES_DLQ"
  ok "[$p] Nada de la orden en $TOPICO_ORDENES_DLQ"

  valor="$(redis_cli GET "pagos:idempotency:$clave" | tr -d '\r')"
  ttl="$(redis_cli TTL "pagos:idempotency:$clave" | tr -d '\r')"
  printf 'GET pagos:idempotency:%s\n%s\nTTL %s\n' "$clave" "$valor" "$ttl" >"$dir/redis.txt"
  [[ "$valor" == "COMPLETADO|$orden|"* ]] || mal "[$p] Redis tiene '$valor' en pagos:idempotency:$clave; se esperaba COMPLETADO"
  [[ "$ttl" =~ ^[0-9]+$ ]] && ((ttl > 0 && ttl <= 86400)) || mal "[$p] TTL de pagos:idempotency:$clave = $ttl"
  ok "[$p] Redis pagos:idempotency:$clave = COMPLETADO, TTL $ttl s"

  k logs "$(pod_consumidor)" >"$dir/log-consumidor.txt" 2>&1 || true
  echo "Líneas 'evento duplicado' en el log del pod actual: $(grep -c 'evento duplicado' "$dir/log-consumidor.txt" || true)" \
    >>"$dir/pagos.txt"

  if [[ "$p" != ninguno ]]; then
    configurar_failpoint "" >"$dir/rollout-desarmar.txt" 2>&1 || mal "[$p] No se pudo desarmar el failpoint"
    armado=0
  fi
}

for p in "${puntos[@]}"; do ronda "$p"; done

paso "Resultado"
echo "Todas las comprobaciones se cumplieron: cada orden se cobró exactamente una vez ($veces publicaciones por ronda)."
k exec "deploy/$CONSUMIDOR" -- /app/cobros resumen >"$evid/cobros-resumen.json" 2>&1 || true
