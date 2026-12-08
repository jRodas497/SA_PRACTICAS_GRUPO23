#!/usr/bin/env bash
set -euo pipefail

# IMPLEMENTACIONES declara el nombre, el Dockerfile y el contexto de cada una, igual que en docker-compose.yml
readonly IMPLEMENTACIONES=(
  "go      services/go/Dockerfile      ."
  "rust    services/rust/Dockerfile    ."
  "java    services/java/Dockerfile    ."
  "dotnet  services/dotnet/Dockerfile  ."
)

# RAIZ es la ruta absoluta de la raíz del repositorio
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly RAIZ

# DATASET es el archivo de eventos que se monta en los contenedores y del que salen los valores esperados
readonly DATASET="$RAIZ/data/eventos.json"

# SERVICIO es el nombre completo del servicio de eventos
readonly SERVICIO="ticketera.v1.EventoService"

# PLAZO_SALUD es la cantidad de segundos que se espera a que la salud responda SERVING
readonly PLAZO_SALUD=90

# PLAZO_TERMINO es la cantidad de segundos que se espera a que termine un contenedor con datos inválidos
readonly PLAZO_TERMINO=60

# PLAZO_LLAMADA es la cantidad máxima de segundos de cada llamada gRPC
readonly PLAZO_LLAMADA=5

# INVALID_ARGUMENT es el código de salida de grpcurl para ese estado, 64 más el código gRPC 3
readonly INVALID_ARGUMENT=67

# NOT_FOUND es el código de salida de grpcurl para ese estado, 64 más el código gRPC 5
readonly NOT_FOUND=69

# PATRON_ERROR reconoce una línea de log que informa un fallo
readonly PATRON_ERROR='error|exception|fail|crit|fatal'

CONTENEDORES=()
SELECCION=()
RESUMEN=()
FALLIDOS=()
PROBADAS=()
DIR_TEMPORAL=""
DIRECCION=""
COMANDO=""
CODIGO=0
NOMBRE=""
APROBADOS=0
TOTAL=0

# limpiar borra los contenedores creados por esta ejecución y el directorio temporal
limpiar() {
  local contenedor
  for contenedor in "${CONTENEDORES[@]}"; do
    docker rm -f -v "$contenedor" >/dev/null 2>&1 || true
  done
  if [[ -n "$DIR_TEMPORAL" ]]; then
    rm -rf "$DIR_TEMPORAL"
  fi
}

# verificar_herramientas termina el script si falta algún programa necesario
verificar_herramientas() {
  local herramienta
  for herramienta in docker grpcurl jq timeout diff cmp; do
    if ! command -v "$herramienta" >/dev/null; then
      echo "falta la herramienta: $herramienta" >&2
      exit 2
    fi
  done
}

# seleccionar deja en SELECCION las implementaciones pedidas, o todas si no se pide ninguna
seleccionar() {
  if (($# == 0)); then
    SELECCION=("${IMPLEMENTACIONES[@]}")
    return
  fi

  local pedido entrada nombre resto encontrada
  local -A vistos=()
  for pedido in "$@"; do
    encontrada=""
    for entrada in "${IMPLEMENTACIONES[@]}"; do
      read -r nombre resto <<<"$entrada"
      if [[ "$nombre" == "$pedido" ]]; then
        encontrada="$entrada"
      fi
    done
    if [[ -z "$encontrada" ]]; then
      echo "implementación desconocida: $pedido" >&2
      echo "disponibles: $(printf '%s\n' "${IMPLEMENTACIONES[@]}" | awk '{print $1}' | paste -sd' ')" >&2
      exit 2
    fi
    if [[ -z "${vistos[$pedido]:-}" ]]; then
      SELECCION+=("$encontrada")
      vistos[$pedido]=1
    fi
  done
}

# aprobar registra un caso correcto de la implementación actual
aprobar() {
  TOTAL=$((TOTAL + 1))
  APROBADOS=$((APROBADOS + 1))
  echo "  PASA   $1"
}

# reprobar registra un caso fallido de la implementación actual y muestra sus detalles
reprobar() {
  TOTAL=$((TOTAL + 1))
  FALLIDOS+=("$NOMBRE: $1")
  echo "  FALLA  $1"
  shift
  if (($# > 0)); then
    printf '%s\n' "$@" | sed -e '/^$/d' -e 's/^/         /'
  fi
}

# invocar llama a un método con grpcurl y deja la respuesta, el error, el comando y el código de salida
invocar() {
  local proto="$1" metodo="$2" cuerpo="$3"
  local orden=(grpcurl -plaintext -connect-timeout "$PLAZO_LLAMADA" -max-time "$PLAZO_LLAMADA"
    -import-path "$RAIZ/proto" -proto "$proto" -emit-defaults -d "$cuerpo" "$DIRECCION" "$metodo")
  COMANDO="${orden[*]@Q}"
  CODIGO=0
  "${orden[@]}" >"$DIR_TEMPORAL/respuesta" 2>"$DIR_TEMPORAL/error" || CODIGO=$?
}

# guardar conserva el código de salida, la respuesta normalizada y el mensaje de error de un caso
guardar() {
  local caso="$1" destino="$DIR_TEMPORAL/resultados/$NOMBRE/$1"
  echo "código de salida $CODIGO" >"$destino"
  if ((CODIGO == 0)); then
    jq -S . "$DIR_TEMPORAL/respuesta" >>"$destino" 2>/dev/null || cat "$DIR_TEMPORAL/respuesta" >>"$destino"
  else
    sed -n 's/^ *Message: //p' "$DIR_TEMPORAL/error" >"$DIR_TEMPORAL/mensajes/$NOMBRE/$caso"
  fi
}

# verificar_respuesta comprueba que la llamada responda exactamente el JSON esperado
verificar_respuesta() {
  local caso="$1" esperado="$5" obtenido
  invocar "$2" "$3" "$4"
  guardar "$caso"
  if ((CODIGO != 0)); then
    reprobar "$caso" "comando: $COMANDO" "esperado: respuesta correcta" \
      "obtenido: código de salida $CODIGO" "$(<"$DIR_TEMPORAL/error")"
    return
  fi
  if ! obtenido="$(jq -S . "$DIR_TEMPORAL/respuesta")"; then
    reprobar "$caso" "comando: $COMANDO" "la respuesta no es JSON"
    return
  fi
  if [[ "$obtenido" == "$esperado" ]]; then
    aprobar "$caso"
  else
    reprobar "$caso" "comando: $COMANDO" "diferencia entre lo esperado (<) y lo obtenido (>):" \
      "$(diff <(echo "$esperado") <(echo "$obtenido") | head -n 20 || true)"
  fi
}

# verificar_codigo comprueba que grpcurl termine con el código de salida esperado
verificar_codigo() {
  local caso="$1" esperado="$5"
  invocar "$2" "$3" "$4"
  guardar "$caso"
  if ((CODIGO == esperado)); then
    aprobar "$caso"
  else
    reprobar "$caso" "comando: $COMANDO" "esperado: código de salida $esperado" \
      "obtenido: código de salida $CODIGO" "$(<"$DIR_TEMPORAL/error")" "$(<"$DIR_TEMPORAL/respuesta")"
  fi
}

# construir crea la imagen de una implementación con el tag de equivalencia
construir() {
  local imagen="$1" dockerfile="$2" contexto="$3"
  docker build -f "$RAIZ/$contexto/$dockerfile" -t "$imagen" "$RAIZ/$contexto" \
    >"$DIR_TEMPORAL/construccion.log" 2>&1
}

# arrancar crea en segundo plano un contenedor que luego borra la limpieza
arrancar() {
  local contenedor="$1"
  shift
  CONTENEDORES+=("$contenedor")
  docker run -d --name "$contenedor" "$@" >/dev/null 2>"$DIR_TEMPORAL/error"
}

# esperar_salud espera a que la salud responda SERVING mientras el contenedor siga en ejecución
esperar_salud() {
  local contenedor="$1" limite=$((SECONDS + PLAZO_SALUD))
  while ((SECONDS < limite)); do
    if [[ "$(docker inspect -f '{{.State.Running}}' "$contenedor")" != true ]]; then
      return 1
    fi
    invocar health.proto grpc.health.v1.Health/Check '{"service":""}'
    if ((CODIGO == 0)) && [[ "$(jq -r .status "$DIR_TEMPORAL/respuesta")" == SERVING ]]; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

# probar_llamadas levanta el servicio y ejecuta los casos de consulta, listado y salud
probar_llamadas() {
  local imagen="$1" contenedor="equivalencia-$$-$NOMBRE" par numero id servicio

  if ! arrancar "$contenedor" -p 127.0.0.1::50051 -v "$DATASET:/data/eventos.json:ro" "$imagen"; then
    reprobar "arranque del contenedor" "$(<"$DIR_TEMPORAL/error")"
    return 1
  fi
  DIRECCION="$(docker port "$contenedor" 50051/tcp 2>/dev/null | head -n 1)" || DIRECCION=""
  if [[ -z "$DIRECCION" ]] || ! esperar_salud "$contenedor"; then
    reprobar "arranque: la salud no llegó a responder SERVING" "docker logs:" \
      "$(docker logs "$contenedor" 2>&1 | tail -n 40)"
    return 1
  fi
  mkdir -p "$DIR_TEMPORAL/resultados/$NOMBRE" "$DIR_TEMPORAL/mensajes/$NOMBRE"
  PROBADAS+=("$NOMBRE")

  for par in "1 EVT-0001" "2 EVT-1000"; do
    read -r numero id <<<"$par"
    verificar_respuesta "$numero  ObtenerEvento $id devuelve el evento del JSON" \
      evento.proto "$SERVICIO/ObtenerEvento" "{\"id\":\"$id\"}" \
      "$(jq -S --arg id "$id" '.[] | select(.id == $id)' "$DATASET")"
  done

  verificar_codigo "3  ObtenerEvento con id vacío: INVALID_ARGUMENT" \
    evento.proto "$SERVICIO/ObtenerEvento" '{"id":""}' "$INVALID_ARGUMENT"
  verificar_codigo "4  ObtenerEvento NO-EXISTE: NOT_FOUND" \
    evento.proto "$SERVICIO/ObtenerEvento" '{"id":"NO-EXISTE"}' "$NOT_FOUND"
  verificar_codigo "5  ObtenerEvento evt-0001: NOT_FOUND" \
    evento.proto "$SERVICIO/ObtenerEvento" '{"id":"evt-0001"}' "$NOT_FOUND"
  verificar_codigo "6  ObtenerEvento EVT-1001: NOT_FOUND" \
    evento.proto "$SERVICIO/ObtenerEvento" '{"id":"EVT-1001"}' "$NOT_FOUND"

  verificar_respuesta "7  ListarEventos devuelve los primeros 50 en orden" \
    evento.proto "$SERVICIO/ListarEventos" '{}' "$(jq -S '{eventos: .[0:50]}' "$DATASET")"

  for servicio in "" "$SERVICIO"; do
    verificar_respuesta "8  Health Check de \"$servicio\": SERVING" \
      health.proto grpc.health.v1.Health/Check "{\"service\":\"$servicio\"}" \
      "$(jq -n -S '{status: "SERVING"}')"
  done

  verificar_codigo "9  Health Check de \"otro\": NOT_FOUND" \
    health.proto grpc.health.v1.Health/Check '{"service":"otro"}' "$NOT_FOUND"

  docker rm -f -v "$contenedor" >/dev/null
}

# probar_datos_invalidos comprueba que el contenedor termine solo, con error y con un mensaje en el log
probar_datos_invalidos() {
  local caso="$1" sufijo="$2" contenedor salida mensaje
  shift 2
  contenedor="equivalencia-$$-$NOMBRE-$sufijo"

  if ! arrancar "$contenedor" "$@"; then
    reprobar "$caso" "no se pudo crear el contenedor" "$(<"$DIR_TEMPORAL/error")"
    return
  fi
  if ! salida="$(timeout "$PLAZO_TERMINO" docker wait "$contenedor")"; then
    reprobar "$caso" "el contenedor no terminó en $PLAZO_TERMINO s" \
      "$(docker logs "$contenedor" 2>&1 | tail -n 20)"
    return
  fi

  docker logs "$contenedor" >"$DIR_TEMPORAL/contenedor.log" 2>&1
  mensaje="$(grep -v '^Picked up ' "$DIR_TEMPORAL/contenedor.log" | grep -i -E -m 1 "$PATRON_ERROR" || true)"
  if ((salida != 0)) && [[ -n "$mensaje" ]]; then
    aprobar "$caso (código $salida)"
    echo "         log: ${mensaje:0:160}"
  else
    reprobar "$caso" "comando: docker run -d ${*@Q}" \
      "esperado: código distinto de 0 y un mensaje de error en el log" \
      "obtenido: código $salida" "$(tail -n 20 "$DIR_TEMPORAL/contenedor.log")"
  fi
  docker rm -f -v "$contenedor" >/dev/null
}

# probar construye la imagen de una implementación y ejecuta todos sus casos
probar() {
  local dockerfile contexto imagen
  read -r NOMBRE dockerfile contexto <<<"$1"
  imagen="ticketera/eventos-$NOMBRE:equivalencia"
  APROBADOS=0
  TOTAL=0

  echo
  echo "== $NOMBRE"
  echo "  construyendo $imagen"
  if ! construir "$imagen" "$dockerfile" "$contexto"; then
    reprobar "construcción de la imagen" "$(tail -n 30 "$DIR_TEMPORAL/construccion.log")"
  elif probar_llamadas "$imagen"; then
    probar_datos_invalidos "10 EVENTOS_PATH a un archivo que no existe" sin-archivo \
      -e EVENTOS_PATH=/data/no-existe.json "$imagen"
    probar_datos_invalidos "10 JSON inválido" json-invalido \
      -v "$DIR_TEMPORAL/invalido.json:/data/eventos.json:ro" "$imagen"
  fi

  RESUMEN+=("$(printf '%-8s %2d de %2d' "$NOMBRE" "$APROBADOS" "$TOTAL")")
}

# comparar contrasta las respuestas y los códigos de cada implementación con los de la primera
comparar() {
  local referencia="${PROBADAS[0]}" otra archivo caso diferencias
  echo
  echo "== comparación de respuestas y códigos contra $referencia"
  for otra in "${PROBADAS[@]:1}"; do
    diferencias=0
    for archivo in "$DIR_TEMPORAL/resultados/$referencia"/*; do
      caso="${archivo##*/}"
      if ! cmp -s "$archivo" "$DIR_TEMPORAL/resultados/$otra/$caso"; then
        diferencias=$((diferencias + 1))
        FALLIDOS+=("$otra difiere de $referencia: $caso")
        echo "  DIFIERE  $otra: $caso"
        (cd "$DIR_TEMPORAL/resultados" && diff -u "$referencia/$caso" "$otra/$caso") |
          sed 's/^/           /' || true
      fi
    done
    if ((diferencias == 0)); then
      echo "  IGUAL    $otra"
    fi
  done
}

# mostrar_mensajes junta por caso los mensajes de error de cada implementación, solo como información
mostrar_mensajes() {
  local archivo caso nombre mensaje texto lineas
  echo
  echo "== mensajes de error (informativo, el contrato solo fija el código)"
  for archivo in "$DIR_TEMPORAL/resultados/${PROBADAS[0]}"/*; do
    caso="${archivo##*/}"
    lineas=()
    for nombre in "${PROBADAS[@]}"; do
      mensaje="$DIR_TEMPORAL/mensajes/$nombre/$caso"
      if [[ -f "$mensaje" ]]; then
        texto="$(<"$mensaje")"
        lineas+=("$(printf '    %-8s %s' "$nombre" "${texto:-(sin mensaje)}")")
      fi
    done
    if ((${#lineas[@]} > 0)); then
      echo "  $caso"
      printf '%s\n' "${lineas[@]}"
    fi
  done
}

# main prepara el entorno, prueba las implementaciones seleccionadas e imprime el resumen
main() {
  local entrada
  verificar_herramientas
  seleccionar "$@"

  trap limpiar EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  DIR_TEMPORAL="$(mktemp -d)"
  echo '[{"id": "EVT-0001"' >"$DIR_TEMPORAL/invalido.json"
  chmod 644 "$DIR_TEMPORAL/invalido.json"

  for entrada in "${SELECCION[@]}"; do
    probar "$entrada"
  done

  if ((${#PROBADAS[@]} >= 2)); then
    comparar
    mostrar_mensajes
  else
    echo
    echo "== comparación omitida: se necesitan al menos dos implementaciones con respuestas"
  fi

  echo
  echo "== resumen (casos aprobados)"
  printf '  %s\n' "${RESUMEN[@]}"
  if ((${#FALLIDOS[@]} > 0)); then
    echo
    echo "fallos:"
    printf '  %s\n' "${FALLIDOS[@]}"
    exit 1
  fi
  echo
  echo "todo correcto"
}

main "$@"
