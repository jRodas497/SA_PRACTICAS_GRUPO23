#!/usr/bin/env bash
# Evolución de esquema (T14): demuestra en el clúster que OrdenCreada v2 entra al Registry bajo la regla
# BACKWARD y que el Registry rechaza un cambio incompatible.
#
# Uso: scripts/schema-evolution.sh
#
# Pasos; se detiene en la primera comprobación que falle:
#   1. La compatibilidad efectiva de ordenes.creadas-value es BACKWARD.
#   2. v1 está registrado (si no, lo registra).
#   3. v2 es compatible con la última versión y se registra.
#   4. El esquema incompatible (monto string) recibe 409 y la última versión no cambia.
#
# Sale con 0 si todo se cumplió, con 1 si una comprobación falló y con 2 si falta algo para empezar. Las
# respuestas crudas y el log quedan en EVIDENCIA_DIR.
#
# Variables (los valores por defecto son los de docs/config-p3.md):
#   KUBE_CONTEXT             contexto de kubectl; por defecto el actual. Solo acepta contextos kind-*
#   NAMESPACE                ticketera-p3
#   TOPICO_ORDENES_CREADAS   ordenes.creadas
#   EVIDENCIA_DIR            evidence/schema-evolution/<fecha-hora>
set -euo pipefail

raiz="$(cd "$(dirname "$0")/.." && pwd)"
source "$raiz/scripts/lib/comun.sh"
source "$raiz/scripts/lib/registry.sh"

NAMESPACE="${NAMESPACE:-ticketera-p3}"
TOPICO_ORDENES_CREADAS="${TOPICO_ORDENES_CREADAS:-ordenes.creadas}"
marca="$(date +%Y%m%d-%H%M%S)"
evid="${EVIDENCIA_DIR:-$raiz/evidence/schema-evolution/$marca}"
subject="$TOPICO_ORDENES_CREADAS-value"

case "$*" in
  "") ;;
  -h | --ayuda) sed -n '5p' "$0" | sed 's/^# //'; exit 0 ;;
  *) falla "opción desconocida: $*. Uso: scripts/schema-evolution.sh" ;;
esac

# Preflight: todo lo que hace falta existe antes de cambiar algo
requiere kubectl curl jq
preflight_kind

mkdir -p "$evid"
exec > >(tee -a "$evid/ejecucion.log") 2>&1
trap cerrar_reenvios EXIT
printf 'Fecha: %s\nContexto: %s\nNamespace: %s\nCommit: %s\n' "$(date -u +%FT%TZ)" "$contexto" "$NAMESPACE" \
  "$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null || echo desconocido)" >"$evid/contexto.txt"

paso() { printf '\n== %s\n' "$1"; }
ok() { echo "[OK] $1" | tee -a "$evid/resumen.txt"; }
mal() {
  echo "[FALLA] $1" | tee -a "$evid/resumen.txt"
  echo "Evidencia: $evid"
  exit 1
}

paso "1. Regla de compatibilidad de $subject"
abrir_registry
nivel="$(compatibilidad_efectiva "$subject" "$evid/registry-compatibilidad.json")"
[[ "$nivel" == BACKWARD ]] ||
  mal "La compatibilidad efectiva de $subject es ${nivel:-desconocida}, no BACKWARD; la fija la instalación"
ok "Compatibilidad efectiva de $subject: BACKWARD"

paso "2. OrdenCreada v1 en el Registry"
codigo="$(registry POST "/subjects/$subject" "$evid/registry-v1.json" "$raiz/schemas/OrdenCreada-v1.avsc")"
estado_v1="ya estaba registrado"
if [[ "$codigo" == 404 ]]; then
  codigo="$(registry POST "/subjects/$subject/versions" "$evid/registry-v1.json" "$raiz/schemas/OrdenCreada-v1.avsc")"
  estado_v1="registrado ahora"
fi
id_v1="$(jq -r '.id // empty' "$evid/registry-v1.json" 2>/dev/null || true)"
[[ "$codigo" == 200 && -n "$id_v1" ]] || mal "No se pudo buscar ni registrar v1: HTTP $codigo $(cat "$evid/registry-v1.json")"
ok "OrdenCreada v1 en $subject con id $id_v1 ($estado_v1)"

paso "3. OrdenCreada v2 en el Registry"
codigo="$(registry POST "/compatibility/subjects/$subject/versions/latest" "$evid/registry-v2-compatibilidad.json" \
  "$raiz/schemas/OrdenCreada-v2.avsc")"
[[ "$codigo" == 200 && "$(jq -r .is_compatible "$evid/registry-v2-compatibilidad.json")" == true ]] ||
  mal "v2 no es compatible con la última versión de $subject: HTTP $codigo $(cat "$evid/registry-v2-compatibilidad.json")"
codigo="$(registry POST "/subjects/$subject/versions" "$evid/registry-v2.json" "$raiz/schemas/OrdenCreada-v2.avsc")"
id_v2="$(jq -r '.id // empty' "$evid/registry-v2.json" 2>/dev/null || true)"
[[ "$codigo" == 200 && -n "$id_v2" ]] || mal "No se pudo registrar v2: HTTP $codigo $(cat "$evid/registry-v2.json")"
ok "OrdenCreada v2 compatible con la última versión de $subject y registrado con id $id_v2"

paso "4. Cambio incompatible: monto como string"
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

echo
echo "Evidencia: $evid"
