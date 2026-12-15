# Funciones comunes de los scripts de la práctica 3. Se cargan con: source "$raiz/scripts/lib/comun.sh"
# Usan NAMESPACE y KUBE_CONTEXT (docs/config-p3.md) y definen `contexto`, `k`, `puerto_local` y `reenvios`.

# falla MENSAJE [CÓDIGO]: termina el script. El código 2 (por defecto) significa "no se pudo empezar"
falla() {
  echo "$1" >&2
  exit "${2:-2}"
}

# requiere HERRAMIENTA...: comprueba que existan antes de tocar el clúster
requiere() {
  local h
  for h in "$@"; do command -v "$h" >/dev/null || falla "Falta la herramienta $h"; done
}

# preflight_kind: fija `contexto` y comprueba que es un clúster kind y que existe el namespace.
# Los scripts cambian cosas en el clúster, así que nunca corren contra un contexto que no sea kind-*
preflight_kind() {
  contexto="${KUBE_CONTEXT:-$(kubectl config current-context 2>/dev/null || true)}"
  [[ "$contexto" == kind-* ]] ||
    falla "El contexto de kubectl es '${contexto:-ninguno}'; este script solo corre en un clúster kind (kind-*)."
  kubectl --context "$contexto" get namespace "$NAMESPACE" >/dev/null ||
    falla "No existe el namespace $NAMESPACE en $contexto"
}

k() { kubectl --context "$contexto" -n "$NAMESPACE" "$@"; }

# reenviar SERVICIO PUERTO: abre un port-forward desde un puerto local libre y deja el número en
# `puerto_local`. Con ":PUERTO" kubectl elige el puerto local, así no choca con lo que ya corre en la
# máquina. El pid queda en `reenvios`; cerrar_reenvios los termina y los scripts la llaman en su trap EXIT
reenvios=()
reenviar() {
  local salida
  salida="$(mktemp)"
  # kubectl directo y no la función k: así $! es el pid de kubectl y no el de un subshell
  kubectl --context "$contexto" -n "$NAMESPACE" port-forward --address 127.0.0.1 "svc/$1" ":$2" >"$salida" 2>&1 &
  reenvios+=("$!")
  puerto_local=""
  for _ in $(seq 100); do
    puerto_local="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$salida")"
    [[ -n "$puerto_local" ]] && break
    kill -0 "${reenvios[-1]}" 2>/dev/null || break
    sleep 0.2
  done
  [[ -n "$puerto_local" ]] || falla "No se pudo abrir el port-forward a svc/$1: $(cat "$salida")"
  rm -f "$salida"
}

cerrar_reenvios() {
  local pid
  for pid in "${reenvios[@]}"; do kill "$pid" 2>/dev/null || true; done
  reenvios=()
}
