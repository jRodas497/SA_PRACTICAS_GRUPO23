#!/bin/sh
set -u
PR_DIR=$(cd "$(dirname "$0")" && pwd)
. "$PR_DIR/lib-pruebas.sh"

TMP=$(mktemp -d)
REPO=$TMP/repo
trap 'rm -rf "$TMP"' EXIT
MAPA_REAL=$PR_DIR/../mapa-servicios.txt
DETECTAR=$PR_DIR/../scripts/detectar-cambios.sh

# g ejecuta git sobre el repositorio temporal con identidad propia, sin tocar ninguna otra configuración
g() {
    git -C "$REPO" -c user.name=prueba -c user.email=prueba@ejemplo.invalido -c commit.gpgsign=false "$@"
}

# crear escribe un archivo con contenido nuevo dentro del repositorio temporal
crear() {
    mkdir -p "$REPO/$(dirname "$1")"
    printf '%s %s\n' "$1" "$(date +%s%N)" >"$REPO/$1"
}

# confirmar agrega todo y crea un commit con el mensaje recibido
confirmar() {
    g add -A >/dev/null
    g commit -q -m "$1"
}

# afectados corre el detector y devuelve los servicios afectados en una sola línea
afectados() {
    rm -rf "$REPO/practica5/ci/salida"
    (
        cd "$REPO" || exit 1
        P5_RAIZ=$REPO P5_MAPA=$REPO/practica5/ci/mapa-servicios.txt sh "$DETECTAR" >"$TMP/log.txt" 2>&1
    )
    cut -d'|' -f1 "$REPO/practica5/ci/salida/afectados.txt" | tr '\n' ' ' | sed 's/ $//'
}

# razones devuelve el contenido completo de afectados.txt de la última corrida
razones() {
    cat "$REPO/practica5/ci/salida/afectados.txt"
}

mkdir -p "$REPO"
git init -q -b develop "$REPO"
mkdir -p "$REPO/practica5/ci"
cp "$MAPA_REAL" "$REPO/practica5/ci/mapa-servicios.txt"
cp "$PR_DIR/../.gitignore" "$REPO/practica5/ci/.gitignore"
crear README.md
crear practica5/servicios/pagos/main.go
crear practica5/servicios/inventario/App.java
crear practica5/proto/pagos.proto
crear practica5/proto/comun.proto
crear practica5/avro/OrdenCreada.avsc
crear practica5/avro/PagoAprobado.avsc
crear practica5/helm/ticketera-servicio/Chart.yaml
crear practica5/helm/valores/pagos/comun.yaml
crear practica5/helm/valores/inventario/comun.yaml
crear practica5/scripts/crear-cluster.sh
crear practica5/infra/kind.yaml
crear practica5/Jenkinsfile
confirmar "inicial"
INICIAL=$(g rev-parse HEAD)

printf '1. commit inicial sin base: se construyen todos\n'
afirmar_igual "sin base en develop" "inventario pagos" "$(unset GIT_PREVIOUS_SUCCESSFUL_COMMIT; BRANCH_NAME=develop afectados)"
afirmar_contiene "la razón dice que no hubo base" "sin base fiable" "$(razones)"

printf '2. solo documentación\n'
crear README.md
crear practica5/docs/pipeline.md
crear practica5/docs/diagramas/pipeline.drawio
crear practica5/servicios/pagos/README.md
confirmar "docs"
afirmar_igual "docs no construyen nada" "" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$INICIAL BRANCH_NAME=develop afectados)"
afirmar_contiene "el log lo dice" "ninguno" "$(cat "$TMP/log.txt")"
DOCS=$(g rev-parse HEAD)

printf '3. un servicio\n'
crear practica5/servicios/pagos/main.go
confirmar "pagos"
afirmar_igual "solo pagos" "pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$DOCS BRANCH_NAME=develop afectados)"
afirmar_contiene "la razón nombra el archivo" "practica5/servicios/pagos/main.go" "$(razones)"
crear practica5/servicios/inventario/App.java
confirmar "inventario"
afirmar_igual "solo inventario respecto del commit anterior" "inventario" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$(g rev-parse HEAD~1) BRANCH_NAME=develop afectados)"

printf '4. ambos servicios y cambios acumulados\n'
afirmar_igual "pagos e inventario desde el docs" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$DOCS BRANCH_NAME=develop afectados)"
afirmar_contiene "la razón de inventario nombra su archivo" "practica5/servicios/inventario/App.java" "$(razones)"

printf '5. rutas compartidas\n'
BASE=$(g rev-parse HEAD)
crear practica5/avro/OrdenCreada.avsc
confirmar "avro de ordenes"
afirmar_igual "un avro que solo declara inventario" "inventario" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
BASE=$(g rev-parse HEAD)
crear practica5/avro/PagoAprobado.avsc
confirmar "avro de pagos"
afirmar_igual "un avro que declaran los dos" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
afirmar_contiene "la razón dice ruta compartida" "ruta compartida" "$(razones)"
BASE=$(g rev-parse HEAD)
crear practica5/proto/comun.proto
confirmar "proto comun"
afirmar_igual "el proto común toca a los dos" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"

printf '6. merge con cambios acumulados\n'
BASE=$(g rev-parse HEAD)
g checkout -q -b feature/x
crear practica5/servicios/pagos/otro.go
confirmar "pagos en la rama"
crear practica5/docs/nota.md
confirmar "docs en la rama"
g checkout -q develop
crear practica5/scripts/otro.sh
confirmar "plataforma en develop"
g merge -q --no-ff feature/x -m "merge de feature/x"
afirmar_igual "el merge trae lo acumulado de la rama" "pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"

printf '7. chart único, values y pipeline\n'
BASE=$(g rev-parse HEAD)
crear practica5/helm/ticketera-servicio/templates/deployment.yaml
confirmar "chart"
afirmar_igual "el chart único reconstruye todo" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
BASE=$(g rev-parse HEAD)
crear practica5/helm/valores/pagos/values-staging.yaml
confirmar "values de pagos"
afirmar_igual "los values de pagos solo afectan a pagos" "pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
afirmar_contiene "la razón dice chart o values" "chart o sus values" "$(razones)"
BASE=$(g rev-parse HEAD)
crear practica5/Jenkinsfile
confirmar "jenkinsfile"
afirmar_igual "el Jenkinsfile reconstruye todo" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
BASE=$(g rev-parse HEAD)
crear practica5/ci/scripts/desplegar.sh
confirmar "script del pipeline"
afirmar_igual "un script de ci reconstruye todo" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
BASE=$(g rev-parse HEAD)
crear practica5/ci/pruebas/prueba-x.sh
crear practica5/ci/README.md
confirmar "pruebas del pipeline"
afirmar_igual "las pruebas y el README de ci no construyen" "" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"

printf '8. fuera de practica5 y plataforma\n'
BASE=$(g rev-parse HEAD)
crear practica1/algo/archivo.go
crear practica4/script.sh
confirmar "otras practicas"
afirmar_igual "otras prácticas se ignoran" "" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"
BASE=$(g rev-parse HEAD)
crear practica5/scripts/crear-cluster.sh
crear practica5/infra/kind.yaml
crear practica5/helm/base-datos/values.yaml
confirmar "plataforma"
afirmar_igual "scripts, infra y base de datos no construyen" "" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$BASE BRANCH_NAME=develop afectados)"

printf '9. base inexistente y ramas\n'
afirmar_igual "base que no existe en develop: todos" "inventario pagos" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=0123456789abcdef0123456789abcdef01234567 BRANCH_NAME=develop afectados)"
afirmar_contiene "el log explica la falta de base" "ninguna fiable" "$(cat "$TMP/log.txt")"
g checkout -q -b feature/y "$INICIAL"
crear practica5/servicios/inventario/Otro.java
confirmar "inventario en feature/y"
afirmar_igual "en otra rama usa el punto de partida con develop" "inventario" "$(unset GIT_PREVIOUS_SUCCESSFUL_COMMIT; BRANCH_NAME=feature/y afectados)"
afirmar_contiene "el log nombra develop" "develop" "$(cat "$TMP/log.txt")"
afirmar_igual "CHANGE_TARGET inexistente: todos" "inventario pagos" "$(unset GIT_PREVIOUS_SUCCESSFUL_COMMIT; BRANCH_NAME=PR-7 CHANGE_TARGET=no-existe afectados)"
g checkout -q develop

printf '10. reconstrucción forzada\n'
afirmar_igual "FORZAR_TODO construye todos" "inventario pagos" "$(P5_FORZAR_TODO=1 GIT_PREVIOUS_SUCCESSFUL_COMMIT=$(g rev-parse HEAD) BRANCH_NAME=develop afectados)"
afirmar_igual "misma base que HEAD: nada" "" "$(GIT_PREVIOUS_SUCCESSFUL_COMMIT=$(g rev-parse HEAD) BRANCH_NAME=develop afectados)"

terminar prueba-detectar-cambios
