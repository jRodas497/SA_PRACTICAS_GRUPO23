# Acceso a la API compatible con Confluent de Apicurio (/apis/ccompat/v7) desde la máquina, por port-forward.
# Necesita comun.sh. Guarda cada respuesta cruda en un archivo, para la evidencia.

SERVICIO_REGISTRY="${SERVICIO_REGISTRY:-apicurio-registry}"

# abrir_registry: port-forward al Service del Registry (puerto 8080); deja la URL base en `registry_url`
abrir_registry() {
  reenviar "$SERVICIO_REGISTRY" 8080
  registry_url="http://127.0.0.1:$puerto_local/apis/ccompat/v7"
}

# registry MÉTODO RUTA SALIDA [ESQUEMA.avsc]: llama al Registry, guarda el cuerpo de la respuesta en SALIDA e
# imprime el código HTTP (000 si no hubo conexión). Con ESQUEMA envía {"schema": "<contenido del .avsc>"}
registry() {
  if [[ -n "${4:-}" ]]; then
    jq -Rs '{schema: .}' <"$4" |
      curl -sS -o "$3" -w '%{http_code}' -X "$1" -H 'Content-Type: application/vnd.schemaregistry.v1+json' \
        --data-binary @- "$registry_url$2" || true
  else
    curl -sS -o "$3" -w '%{http_code}' -X "$1" "$registry_url$2" || true
  fi
}

# compatibilidad_efectiva SUBJECT SALIDA: imprime la regla que el Registry aplica al subject.
# GET /config/SUBJECT sin ?defaultToGlobal=true responde NONE cuando la regla es global (Apicurio 3.3.6), y
# si el subject todavía no existe responde 404: entonces vale la regla global, GET /config
compatibilidad_efectiva() {
  local codigo
  codigo="$(registry GET "/config/$1?defaultToGlobal=true" "$2")"
  [[ "$codigo" == 404 ]] && codigo="$(registry GET /config "$2")"
  [[ "$codigo" == 200 ]] || falla "El Registry respondió $codigo al pedir la compatibilidad: $(cat "$2" 2>/dev/null)"
  jq -r '.compatibilityLevel // .compatibility // empty' "$2"
}
