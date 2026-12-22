#!/bin/sh
set -u
PR_DIR=$(cd "$(dirname "$0")" && pwd)
. "$PR_DIR/lib-pruebas.sh"

if [ "${P5_PRUEBAS_DOCKER:-0}" != 1 ]; then
    printf '  OMITE  prueba con Docker; se activa con P5_PRUEBAS_DOCKER=1\n'
    exit 0
fi

SCRIPTS=$PR_DIR/../scripts
POD=$PR_DIR/../agente/pod-agente.yaml
RED=p5ci-red
REGISTRO=p5ci-registro
KANIKO_OFICIAL=gcr.io/kaniko-project/executor@sha256:2562c4fe551399514277ffff7dcca9a3b1628c4ea38cb017d7286dc6ea52f4cd

# imagen_de imprime la imagen fijada en el pod agente para el contenedor recibido
imagen_de() {
    awk -v n="$1" '$1 == "-" && $2 == "name:" {actual = $3} $1 == "image:" && actual == n {print $2; exit}' "$POD"
}

KANIKO_FORK=$(imagen_de kaniko)
TRIVY=$(imagen_de trivy)
HELM=$(imagen_de helm)

TMP=$(mktemp -d)
chmod 0777 "$TMP"
WS=$TMP/ws
mkdir -p "$WS/practica5/servicios/ejemplo" "$WS/cache"
chmod -R 0777 "$WS"

# limpiar elimina los recursos de Docker que crea esta prueba y la carpeta temporal
limpiar() {
    docker rm -f "$REGISTRO" >/dev/null 2>&1
    docker network rm "$RED" >/dev/null 2>&1
    rm -rf "$TMP"
}
trap limpiar EXIT

docker rm -f "$REGISTRO" >/dev/null 2>&1
docker network rm "$RED" >/dev/null 2>&1
docker network create "$RED" >/dev/null
docker run -d --name "$REGISTRO" --network "$RED" registry@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373 >/dev/null
sleep 2

cat >"$WS/mapa.txt" <<MAPA
ejemplo|go|practica5/servicios/ejemplo|x|go|true|true|true|x|practica5/servicios/ejemplo/Dockerfile|practica5/servicios/ejemplo|x|x|ejemplo|9090|x
MAPA

# paso corre un script del pipeline dentro de una imagen, con el workspace montado y el registro de prueba sin TLS
paso() {
    p_imagen=$1
    p_usuario=$2
    shift 2
    docker run --rm --network "$RED" --user "$p_usuario" -v "$SCRIPTS:/s:ro" -v "$WS:/ws" \
        -e P5_RAIZ=/ws -e P5_MAPA=/ws/mapa.txt -e P5_SALIDA=/ws/salida -e P5_CACHE=/ws/cache \
        -e P5_REGISTRO_INSEGURO=1 -e REGISTRO="$REGISTRO:5000" -e TAG="$TAG" -e HOME=/tmp -e COMMIT=0123456789abcdef0123456789abcdef01234567 \
        --entrypoint sh "$p_imagen" -c "sh /s/$*" >"$TMP/salida.txt" 2>&1
}

# estado imprime una clave del estado del servicio de prueba
estado() {
    sed -n "s/^$1=//p" "$WS/salida/estado/ejemplo.env" | tail -n 1
}

# dockerfile_limpio escribe un Dockerfile con RUN --mount=type=cache sobre una base sin vulnerabilidades críticas
dockerfile_limpio() {
    cat >"$WS/practica5/servicios/ejemplo/Dockerfile" <<'DOCKERFILE'
FROM busybox:1.37.0
RUN --mount=type=cache,target=/cache mkdir -p /cache && echo hola > /cache/a && cp /cache/a /salida
CMD ["cat", "/salida"]
DOCKERFILE
}

# dockerfile_vulnerable escribe un Dockerfile sobre una base vieja con vulnerabilidades críticas conocidas
dockerfile_vulnerable() {
    cat >"$WS/practica5/servicios/ejemplo/Dockerfile" <<'DOCKERFILE'
FROM alpine:3.12.0
RUN echo vieja > /vieja
CMD ["cat", "/vieja"]
DOCKERFILE
}

NUMERO=0
for KANIKO in "$KANIKO_FORK" "$KANIKO_OFICIAL"; do
    NUMERO=$((NUMERO + 1))
    TAG=$(printf '%07d' "$NUMERO" | tr '0-9' 'a-j')
    printf '== Kaniko %s\n' "${KANIKO%%@*}"
    dockerfile_limpio
    rm -rf "$WS/salida"
    mkdir -p "$WS/salida"
    chmod 0777 "$WS/salida"

    paso "$HELM" 1000:1000 construir-imagen.sh existe ejemplo
    afirmar_igual "el tag nuevo no existe en el registro" "no" "$(estado REUTILIZADA)"
    paso "$KANIKO" 0:0 construir-imagen.sh construir ejemplo
    afirmar_codigo "Kaniko construye y publica con RUN --mount=type=cache" 0 $?
    DIGEST_ARCHIVO=$(estado DIGEST_ARCHIVO)
    afirmar_contiene "el digest del archivo tiene forma sha256" "sha256:" "$DIGEST_ARCHIVO"
    paso "$HELM" 1000:1000 construir-imagen.sh verificar ejemplo
    afirmar_codigo "el tag del registro apunta al digest construido" 0 $?
    afirmar_igual "digest del archivo igual al del registro" "$DIGEST_ARCHIVO" "$(estado DIGEST_REGISTRO)"
    paso "$TRIVY" 1000:1000 escanear-imagen.sh ejemplo
    afirmar_codigo "Trivy aprueba la imagen limpia" 0 $?
    afirmar_igual "digest escaneado igual al del archivo" "$DIGEST_ARCHIVO" "$(estado DIGEST_ESCANEADO)"
    afirmar_igual "resultado del escaneo ok" "ok" "$(estado ESCANEO_RESULTADO)"

    paso "$HELM" 1000:1000 construir-imagen.sh existe ejemplo
    afirmar_igual "segunda corrida: el tag ya existe" "si" "$(estado REUTILIZADA)"
    afirmar_igual "segunda corrida: el digest no cambia" "$DIGEST_ARCHIVO" "$(estado DIGEST)"
    dockerfile_vulnerable
    paso "$KANIKO" 0:0 construir-imagen.sh construir ejemplo
    afirmar_contiene "segunda corrida: Kaniko no corre" "se reutiliza la imagen" "$(cat "$TMP/salida.txt")"
    paso "$HELM" 1000:1000 construir-imagen.sh existe ejemplo
    afirmar_igual "aunque cambie el Dockerfile el digest del tag sigue igual" "$DIGEST_ARCHIVO" "$(estado DIGEST_REGISTRO)"
done

printf '== imagen con CRITICAL\n'
TAG=fffffff
dockerfile_vulnerable
paso "$HELM" 1000:1000 construir-imagen.sh existe ejemplo
paso "$KANIKO_FORK" 0:0 construir-imagen.sh construir ejemplo
afirmar_codigo "la imagen vieja se construye y publica" 0 $?
DIGEST_VIEJA=$(estado DIGEST)
paso "$TRIVY" 1000:1000 escanear-imagen.sh ejemplo
afirmar_codigo "Trivy hace fallar el escaneo" 1 $?
afirmar_contiene "el mensaje dice que queda publicada y no se despliega" "queda publicada pero no se despliega" "$(cat "$TMP/salida.txt")"
CRITICAS=$(estado CRITICAS)
printf '  INFO   críticas contadas por Trivy: %s\n' "$CRITICAS"
[ "${CRITICAS:-0}" -ge 1 ] && HAY_CRITICAS=si || HAY_CRITICAS=no
afirmar_igual "se cuenta al menos una crítica" "si" "$HAY_CRITICAS"
afirmar_igual "el estado queda como criticas" "criticas" "$(estado ESCANEO_RESULTADO)"
paso "$HELM" 1000:1000 construir-imagen.sh verificar ejemplo
afirmar_codigo "la imagen con CRITICAL sigue en el registro" 0 $?
afirmar_igual "y con el mismo digest" "$DIGEST_VIEJA" "$(estado DIGEST_REGISTRO)"

terminar prueba-docker-imagen
