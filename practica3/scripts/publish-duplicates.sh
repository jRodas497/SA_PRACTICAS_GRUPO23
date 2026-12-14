#!/usr/bin/env bash
# Prueba de duplicados (T15): publica el mismo OrdenCreada N veces en ordenes.creadas. Corre como Job dentro
# del clúster con la imagen del productor; no necesita el servidor gRPC ni port-forward.
#
# Uso: scripts/publish-duplicates.sh [--veces 100] [--idempotency-key CLAVE] [--version 1|2]
#
# stdout: una línea JSON con ordenId, idempotencyKey, enviados, confirmados, particion, offsetInicial y
# offsetFinal (y error si falló). El log del Job va a stderr. Sale con 0 solo si Kafka confirmó los N envíos
# con acks=all, con 1 si falló la publicación y con 2 si las opciones o la configuración no son válidas.
#
# Variables (valores provisionales hasta que docs/config-p3.md fije los nombres):
#   KUBE_CONTEXT             contexto de kubectl; por defecto el actual. Solo acepta contextos kind-*
#   NAMESPACE                ticketera-p3
#   IMAGEN_PRODUCTOR         ticketera/productor-ordenes:dev (cargada con kind load docker-image)
#   KAFKA_BOOTSTRAP_SERVERS  ticketera-kafka-bootstrap:9092
#   SCHEMA_REGISTRY_URL      http://apicurio-registry:8080/apis/ccompat/v7
#   TOPICO_ORDENES_CREADAS   ordenes.creadas
#   ORDEN_ESQUEMA_VERSION    1 (si no se pasa --version)
#   LIMITE_SEGUNDOS          300 (tiempo máximo del Job)
set -euo pipefail

NAMESPACE="${NAMESPACE:-ticketera-p3}"
IMAGEN_PRODUCTOR="${IMAGEN_PRODUCTOR:-ticketera/productor-ordenes:dev}"
KAFKA_BOOTSTRAP_SERVERS="${KAFKA_BOOTSTRAP_SERVERS:-ticketera-kafka-bootstrap:9092}"
SCHEMA_REGISTRY_URL="${SCHEMA_REGISTRY_URL:-http://apicurio-registry:8080/apis/ccompat/v7}"
TOPICO_ORDENES_CREADAS="${TOPICO_ORDENES_CREADAS:-ordenes.creadas}"
ORDEN_ESQUEMA_VERSION="${ORDEN_ESQUEMA_VERSION:-1}"
LIMITE_SEGUNDOS="${LIMITE_SEGUNDOS:-300}"

uso() { sed -n '5p' "$0" | sed 's/^# //'; }
falla() { echo "$1" >&2; exit "${2:-2}"; }

# Los valores van dentro del manifiesto YAML: solo se aceptan caracteres que no pueden romperlo
seguro() { [[ "$2" =~ ^[A-Za-z0-9._:/@,-]+$ ]] || falla "$1 tiene caracteres no permitidos: $2"; }

# Opciones: se pasan tal cual a la herramienta, que valida los rangos y la clave con las reglas de CrearOrden
args=()
while (($#)); do
  case "$1" in
    -h | --ayuda) uso; exit 0 ;;
    --veces | --idempotency-key | --version)
      (($# >= 2)) || falla "$1: falta el valor"
      seguro "$1" "$2"
      args+=("$1" "$2")
      shift 2 ;;
    *) falla "opción desconocida: $1
$(uso)" ;;
  esac
done
for variable in NAMESPACE IMAGEN_PRODUCTOR KAFKA_BOOTSTRAP_SERVERS SCHEMA_REGISTRY_URL TOPICO_ORDENES_CREADAS \
  ORDEN_ESQUEMA_VERSION; do
  seguro "$variable" "${!variable}"
done
[[ "$LIMITE_SEGUNDOS" =~ ^[0-9]+$ ]] || falla "LIMITE_SEGUNDOS debe ser un número de segundos"

# Preflight: el Job escribe en Kafka, así que solo corre en el clúster kind de la práctica
contexto="${KUBE_CONTEXT:-$(kubectl config current-context 2>/dev/null || true)}"
[[ "$contexto" == kind-* ]] ||
  falla "El contexto de kubectl es '${contexto:-ninguno}'; esta prueba solo corre en un clúster kind (kind-*)."
k() { kubectl --context "$contexto" -n "$NAMESPACE" "$@"; }
kubectl --context "$contexto" get namespace "$NAMESPACE" >/dev/null ||
  falla "No existe el namespace $NAMESPACE en $contexto"

job="publicar-duplicados-$(date +%Y%m%d-%H%M%S)"
lista_args=""
for a in "${args[@]}"; do lista_args+="${lista_args:+, }\"$a\""; done
echo "Contexto $contexto, namespace $NAMESPACE: creando el Job $job con $IMAGEN_PRODUCTOR" >&2

k create -f - >&2 <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: $job
  labels:
    app.kubernetes.io/name: publicar-duplicados
    app.kubernetes.io/part-of: ticketera-p3
spec:
  # Sin reintentos: otro intento del Job mandaría otros N mensajes y la prueba dejaría de ser de N
  backoffLimit: 0
  activeDeadlineSeconds: $LIMITE_SEGUNDOS
  # El Job y su log se borran solos una hora después de terminar
  ttlSecondsAfterFinished: 3600
  template:
    metadata:
      labels:
        app.kubernetes.io/name: publicar-duplicados
    spec:
      restartPolicy: Never
      securityContext:
        runAsNonRoot: true
      containers:
        - name: publicador
          image: $IMAGEN_PRODUCTOR
          imagePullPolicy: IfNotPresent
          command: ["java", "-XX:MaxRAMPercentage=75", "-cp", "/app/productor-ordenes.jar",
                    "ticketera.ordenes.duplicados.HerramientaDuplicados"]
          args: [$lista_args]
          env:
            - {name: KAFKA_BOOTSTRAP_SERVERS, value: "$KAFKA_BOOTSTRAP_SERVERS"}
            - {name: SCHEMA_REGISTRY_URL, value: "$SCHEMA_REGISTRY_URL"}
            - {name: TOPICO_ORDENES_CREADAS, value: "$TOPICO_ORDENES_CREADAS"}
            - {name: ORDEN_ESQUEMA_VERSION, value: "$ORDEN_ESQUEMA_VERSION"}
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {memory: 512Mi}
EOF

# Si el script se rinde, borra su Job: un pod pendiente que arranque después mandaría N mensajes inesperados
abandonar() {
  k delete job "$job" --wait=false >/dev/null 2>&1 || true
  falla "$1 Se borró el Job $job." 1
}

# Espera a que el Job termine; si el pod no puede arrancar (imagen no cargada) avisa sin esperar el límite
fin=$((SECONDS + LIMITE_SEGUNDOS + 30))
while :; do
  estado="$(k get job "$job" -o jsonpath='{.status.succeeded}/{.status.failed}' || true)"
  [[ "$estado" == 1/* || "$estado" == */1 ]] && break
  espera="$(k get pods -l job-name="$job" \
    -o jsonpath='{.items[0].status.containerStatuses[0].state.waiting.reason}' 2>/dev/null || true)"
  case "$espera" in
    ErrImagePull | ImagePullBackOff | ErrImageNeverPull | InvalidImageName)
      abandonar "El pod no arranca ($espera). ¿Cargaste la imagen? kind load docker-image $IMAGEN_PRODUCTOR." ;;
  esac
  ((SECONDS < fin)) || abandonar "El Job no terminó en $LIMITE_SEGUNDOS s."
  sleep 2
done

# El log mezcla stdout y stderr del contenedor: la línea JSON va a stdout y el resto a stderr
log="$(k logs "job/$job" 2>&1 || true)"
grep -v '^{"ordenId"' <<<"$log" >&2 || true
grep '^{"ordenId"' <<<"$log" | tail -n 1 || true
codigo="$(k get pods -l job-name="$job" \
  -o jsonpath='{.items[0].status.containerStatuses[0].state.terminated.exitCode}' 2>/dev/null || true)"
echo "Job $job terminó con código ${codigo:-desconocido}; log: kubectl -n $NAMESPACE logs job/$job" >&2
[[ "$codigo" =~ ^[0-9]+$ ]] && exit "$codigo"
exit 1
