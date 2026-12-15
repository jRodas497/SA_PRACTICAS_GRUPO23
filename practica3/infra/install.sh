#!/usr/bin/env bash
# Instala o actualiza en un clúster kind la infraestructura de eventos y las aplicaciones de ticketera-p3
#
# Uso: infra/install.sh   (desde cualquier carpeta; repetirlo es seguro)
#
# Usa el kubeconfig del entorno. Variables y valores por defecto:
#   NOMBRE_CLUSTER        ticketera-p3; si no existe, se crea con infra/kind.yaml
#   KUBE_CONTEXT          kind-ticketera-p3; debe ser kind-<NOMBRE_CLUSTER>
#   NAMESPACE             ticketera-p3; es el único valor posible porque los manifiestos lo fijan
#   IMAGEN_PRODUCTOR      ticketera/productor-ordenes:dev
#   IMAGEN_CONSUMIDOR     ticketera/consumidor-pagos:dev
#   PLATAFORMA            linux/amd64; plataforma que se guarda al cargar una imagen como archivo
#   LIMITE_PASO_SEGUNDOS  900; espera máxima de cada operación
set -euo pipefail

raiz="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../scripts/lib/comun.sh
source "$raiz/scripts/lib/comun.sh"
# shellcheck source=../scripts/lib/registry.sh
source "$raiz/scripts/lib/registry.sh"

NOMBRE_CLUSTER="${NOMBRE_CLUSTER:-ticketera-p3}"
KUBE_CONTEXT="${KUBE_CONTEXT:-kind-ticketera-p3}"
NAMESPACE="${NAMESPACE:-ticketera-p3}"
IMAGEN_PRODUCTOR="${IMAGEN_PRODUCTOR:-ticketera/productor-ordenes:dev}"
IMAGEN_CONSUMIDOR="${IMAGEN_CONSUMIDOR:-ticketera/consumidor-pagos:dev}"
PLATAFORMA="${PLATAFORMA:-linux/amd64}"
LIMITE_PASO_SEGUNDOS="${LIMITE_PASO_SEGUNDOS:-900}"

IMAGENES_INFRAESTRUCTURA=(
  quay.io/strimzi/operator:1.3.1
  quay.io/strimzi/kafka:1.3.1-kafka-4.3.2
  quay.io/apicurio/apicurio-registry:3.3.6
  redis:8.12.2-alpine
)

paso_actual=""
recurso_actual=""
archivo_imagen=""
temporal=""
nodos=()

# curl limita a 30 segundos cada llamada al Registry
curl() { command curl --max-time 30 "$@"; }

# paso anuncia un paso y guarda el recurso que conviene revisar si falla
paso() {
  paso_actual="$1"
  recurso_actual="${2:-}"
  printf '\n== %s\n' "$1"
}

# diagnostico muestra los comandos de kubectl para investigar el paso que falló
diagnostico() {
  local kc="kubectl --context $KUBE_CONTEXT -n $NAMESPACE"
  echo "Para diagnosticar:"
  echo "  $kc get pods"
  echo "  $kc describe ${recurso_actual:-pod <pod>}"
  echo "  $kc logs ${recurso_actual:-<pod>}"
  echo "  $kc get events --sort-by=.lastTimestamp"
}

# al_salir cierra los port-forward, borra los temporales e informa el paso que falló
al_salir() {
  local codigo=$?
  cerrar_reenvios
  [[ -z "$archivo_imagen" ]] || rm -f "$archivo_imagen"
  [[ -z "$temporal" ]] || rm -rf "$temporal"
  if ((codigo != 0)) && [[ -n "$paso_actual" ]]; then
    printf '\nFalló el paso: %s (código %s)\n' "$paso_actual" "$codigo" >&2
    diagnostico >&2
  fi
  exit "$codigo"
}

# validar_variables rechaza valores que harían operar sobre otro clúster o romper los manifiestos
validar_variables() {
  local imagen
  [[ "$KUBE_CONTEXT" == kind-* ]] ||
    falla "KUBE_CONTEXT es '$KUBE_CONTEXT'; la instalación solo corre en un clúster kind (kind-*)"
  [[ "$KUBE_CONTEXT" == "kind-$NOMBRE_CLUSTER" ]] ||
    falla "KUBE_CONTEXT ($KUBE_CONTEXT) no corresponde a NOMBRE_CLUSTER ($NOMBRE_CLUSTER): se esperaba kind-$NOMBRE_CLUSTER"
  [[ "$NAMESPACE" == ticketera-p3 ]] || falla "NAMESPACE debe ser ticketera-p3: los manifiestos lo fijan"
  [[ "$LIMITE_PASO_SEGUNDOS" =~ ^[1-9][0-9]*$ ]] || falla "LIMITE_PASO_SEGUNDOS debe ser un número de segundos"
  for imagen in "$IMAGEN_PRODUCTOR" "$IMAGEN_CONSUMIDOR"; do
    [[ "$imagen" =~ ^[A-Za-z0-9._/:-]+:[A-Za-z0-9._-]+$ ]] || falla "Nombre de imagen no válido o sin etiqueta: $imagen"
  done
  contexto="$KUBE_CONTEXT"
}

# preflight comprueba las herramientas y deja el clúster kind creado y con el nodo listo
preflight() {
  local clusteres lista
  paso "a. Herramientas y clúster"
  requiere docker kubectl kind jq timeout
  type -P curl >/dev/null || falla "Falta la herramienta curl"
  docker info >/dev/null 2>&1 || falla "El servicio de Docker no responde"
  clusteres="$(kind get clusters)"
  if grep -Fxq "$NOMBRE_CLUSTER" <<<"$clusteres"; then
    echo "El clúster $NOMBRE_CLUSTER ya existe"
  else
    echo "Creando el clúster $NOMBRE_CLUSTER"
    timeout "$LIMITE_PASO_SEGUNDOS" kind create cluster --name "$NOMBRE_CLUSTER" \
      --config "$raiz/infra/kind.yaml" --wait 120s
  fi
  kubectl --context "$KUBE_CONTEXT" config get-contexts "$KUBE_CONTEXT" >/dev/null 2>&1 ||
    falla "El contexto $KUBE_CONTEXT no está en el kubeconfig activo. Exportar KUBECONFIG con el archivo del clúster o \
ejecutar: kind export kubeconfig --name $NOMBRE_CLUSTER"
  k wait --for=condition=Ready node --all --timeout="${LIMITE_PASO_SEGUNDOS}s"
  lista="$(kind get nodes --name "$NOMBRE_CLUSTER")"
  mapfile -t nodos <<<"$lista"
}

# nombre_completo imprime la imagen con registro, tal como la lista crictl
nombre_completo() {
  local primero="${1%%/*}"
  if [[ "$1" != */* ]]; then
    echo "docker.io/library/$1"
  elif [[ "$primero" == *.* || "$primero" == *:* || "$primero" == localhost ]]; then
    echo "$1"
  else
    echo "docker.io/$1"
  fi
}

# en_nodo indica si la imagen ya está en todos los nodos del clúster
en_nodo() {
  local nodo imagen
  imagen="$(nombre_completo "$1")"
  for nodo in "${nodos[@]}"; do
    docker exec "$nodo" crictl images --output json |
      jq -e --arg imagen "$imagen" 'any(.images[].repoTags[]?; . == $imagen)' >/dev/null || return 1
  done
}

# en_docker indica si la imagen existe en el Docker local
en_docker() { docker image inspect "$1" >/dev/null 2>&1; }

# cargar_imagen lleva una imagen local al nodo y, si la carga directa falla, la carga desde un archivo
cargar_imagen() {
  echo "Cargando $1 en el clúster"
  if ! timeout "$LIMITE_PASO_SEGUNDOS" kind load docker-image "$1" --name "$NOMBRE_CLUSTER"; then
    echo "La carga directa falló; se carga $1 desde un archivo de $PLATAFORMA"
    mkdir -p "$HOME/.cache/kind-imagenes"
    archivo_imagen="$HOME/.cache/kind-imagenes/imagen.tar"
    timeout "$LIMITE_PASO_SEGUNDOS" docker save --platform "$PLATAFORMA" "$1" -o "$archivo_imagen"
    timeout "$LIMITE_PASO_SEGUNDOS" kind load image-archive "$archivo_imagen" --name "$NOMBRE_CLUSTER"
    rm -f "$archivo_imagen"
    archivo_imagen=""
  fi
  en_nodo "$1" || falla "La imagen $1 no quedó en el nodo" 1
}

# preparar_infraestructura deja en el nodo las imágenes de Strimzi, Apicurio y Redis
preparar_infraestructura() {
  local imagen
  paso "b. Imágenes de la infraestructura"
  for imagen in "${IMAGENES_INFRAESTRUCTURA[@]}"; do
    if en_nodo "$imagen"; then
      echo "Ya está en el nodo: $imagen"
      continue
    fi
    if ! en_docker "$imagen"; then
      timeout "$LIMITE_PASO_SEGUNDOS" docker pull "$imagen" ||
        falla "Falta la imagen $imagen: no está en el nodo ni en Docker y no se pudo descargar (revisar la conexión a internet)" 1
    fi
    cargar_imagen "$imagen"
  done
}

# preparar_aplicacion deja en el nodo la imagen de una aplicación y la construye si no existe
preparar_aplicacion() {
  local imagen="$1" dockerfile="$2"
  if en_nodo "$imagen"; then
    echo "Ya está en el nodo: $imagen"
    return 0
  fi
  if ! en_docker "$imagen"; then
    echo "Construyendo $imagen con $dockerfile"
    (cd "$raiz" && timeout "$LIMITE_PASO_SEGUNDOS" docker build -f "$dockerfile" -t "$imagen" .) ||
      falla "Falta la imagen $imagen y su build falló (la primera vez necesita internet para las imágenes base y las dependencias)" 1
  fi
  cargar_imagen "$imagen"
}

# preparar_aplicaciones deja en el nodo la imagen del productor y, si se puede, la del consumidor
preparar_aplicaciones() {
  paso "c. Imágenes de las aplicaciones"
  preparar_aplicacion "$IMAGEN_PRODUCTOR" producer/Dockerfile
  if [[ -f "$raiz/consumer/Dockerfile" ]] || en_nodo "$IMAGEN_CONSUMIDOR" || en_docker "$IMAGEN_CONSUMIDOR"; then
    preparar_aplicacion "$IMAGEN_CONSUMIDOR" consumer/Dockerfile
  else
    echo "AVISO: no existe consumer/Dockerfile ni la imagen $IMAGEN_CONSUMIDOR; se omite el consumidor"
  fi
}

# desplegar_infraestructura aplica en orden el namespace, Strimzi, Kafka, los tópicos, Apicurio y Redis
desplegar_infraestructura() {
  local espera="--timeout=${LIMITE_PASO_SEGUNDOS}s"

  paso "d. Namespace"
  k apply -f "$raiz/infra/namespace.yaml"

  paso "d. Operador de Strimzi" deployment/strimzi-cluster-operator
  k apply --server-side -f "$raiz/infra/strimzi/strimzi-cluster-operator-1.3.1.yaml"
  k wait --for=condition=Established crd -l app=strimzi "$espera"
  k wait --for=condition=Available deployment/strimzi-cluster-operator "$espera"

  paso "d. Clúster de Kafka" kafka/ticketera
  k apply -f "$raiz/infra/kafka/kafka.yaml"
  k wait --for=condition=Ready kafka/ticketera "$espera"

  paso "d. Tópicos" kafkatopic
  k apply -f "$raiz/infra/kafka/topics.yaml"
  k wait --for=condition=Ready kafkatopic/ordenes-creadas kafkatopic/pagos-procesados kafkatopic/ordenes-dlq "$espera"

  paso "d. Apicurio Registry y Redis" deployment/apicurio-registry
  k apply -f "$raiz/infra/apicurio/apicurio-registry.yaml"
  k apply -f "$raiz/infra/redis/redis.yaml"
  k rollout status deployment/apicurio-registry "$espera"
  paso "d. Redis" deployment/redis
  k rollout status deployment/redis "$espera"
}

# registrar_esquema registra la versión 1 de un subject si no tiene ninguna y exige compatibilidad BACKWARD
registrar_esquema() {
  local subject="$1" esquema="$raiz/schemas/$2" salida="$temporal/$1.json" codigo nivel
  codigo="$(registry GET "/subjects/$subject/versions" "$salida")"
  if [[ "$codigo" == 200 ]] && jq -e 'length > 0' "$salida" >/dev/null; then
    echo "$subject ya tiene versiones: $(jq -c . "$salida")"
  else
    [[ "$codigo" == 200 || "$codigo" == 404 ]] ||
      falla "El Registry respondió $codigo al consultar $subject: $(cat "$salida" 2>/dev/null)" 1
    codigo="$(registry POST "/subjects/$subject/versions" "$salida" "$esquema")"
    [[ "$codigo" == 200 ]] || falla "No se pudo registrar $subject: HTTP $codigo $(cat "$salida" 2>/dev/null)" 1
    echo "$subject registrado con $2 (id $(jq -r .id "$salida"))"
  fi
  nivel="$(compatibilidad_efectiva "$subject" "$salida")"
  [[ "$nivel" == BACKWARD ]] ||
    falla "La compatibilidad efectiva de $subject es ${nivel:-desconocida} y debe ser BACKWARD" 1
  echo "$subject: compatibilidad BACKWARD"
}

# registrar_esquemas registra los tres esquemas iniciales por un port-forward temporal al Registry
registrar_esquemas() {
  paso "e. Esquemas en el Registry" deployment/apicurio-registry
  temporal="$(mktemp -d)"
  abrir_registry
  registrar_esquema ordenes.creadas-value OrdenCreada-v1.avsc
  registrar_esquema pagos.procesados-value PagoProcesado.avsc
  registrar_esquema ordenes.dlq-value OrdenDLQ.avsc
  cerrar_reenvios
}

# aplicar_con_imagen aplica un manifiesto reemplazando su imagen por la indicada en las variables
aplicar_con_imagen() {
  sed "s|image: $2\$|image: $3|" "$raiz/$1" | k apply -f -
}

# desplegar_aplicaciones aplica la configuración, el volumen, el productor y, si se puede, el consumidor
desplegar_aplicaciones() {
  local espera="--timeout=${LIMITE_PASO_SEGUNDOS}s"

  paso "f. Configuración y volumen del registro de cobros"
  k apply -f "$raiz/infra/apps/configuracion.yaml"
  k apply -f "$raiz/infra/apps/pagos-ledger-pvc.yaml"

  paso "f. Productor de órdenes" deployment/productor-ordenes
  aplicar_con_imagen infra/apps/productor-ordenes.yaml ticketera/productor-ordenes:dev "$IMAGEN_PRODUCTOR"
  k rollout status deployment/productor-ordenes "$espera"

  paso "f. Consumidor de pagos" deployment/consumidor-pagos
  if [[ -f "$raiz/infra/apps/consumidor-pagos.yaml" ]] && en_nodo "$IMAGEN_CONSUMIDOR"; then
    aplicar_con_imagen infra/apps/consumidor-pagos.yaml ticketera/consumidor-pagos:dev "$IMAGEN_CONSUMIDOR"
    k rollout status deployment/consumidor-pagos "$espera"
  else
    echo "AVISO: se omite el consumidor porque falta su manifiesto o su imagen"
  fi
}

# resumen lista los pods y los port-forward habituales
resumen() {
  local kc="kubectl --context $KUBE_CONTEXT -n $NAMESPACE"
  paso "g. Resumen"
  k get pods
  echo
  echo "Instalación completa. Cada port-forward queda corriendo en su terminal:"
  echo "  $kc port-forward svc/productor-ordenes 25051:50051"
  echo "  $kc port-forward svc/apicurio-registry 28080:8080"
  echo "  $kc port-forward svc/redis 26379:6379"
}

trap al_salir EXIT
validar_variables
preflight
preparar_infraestructura
preparar_aplicaciones
desplegar_infraestructura
registrar_esquemas
desplegar_aplicaciones
resumen
