#!/bin/sh
set -u
PR_DIR=$(cd "$(dirname "$0")" && pwd)
. "$PR_DIR/lib-pruebas.sh"

CI=$PR_DIR/..
P5=$CI/..
POD=$CI/agente/pod-agente.yaml
POD_SIN_COMENTARIOS=$(grep -v '^[[:space:]]*#' "$POD")

printf '1. imágenes del pod agente\n'
SIN_DIGEST=$(grep -E '^[[:space:]]+image:' "$POD" | grep -vc '@sha256:[0-9a-f]\{64\}$')
afirmar_igual "todas las imágenes llevan digest" "0" "$SIN_DIGEST"
SIN_TAG=$(grep -E '^[[:space:]]+image:' "$POD" | grep -vc ':[v0-9][^@]*@sha256')
afirmar_igual "todas las imágenes llevan tag de versión" "0" "$SIN_TAG"
CONTENEDORES=$(grep -c '^      image:' "$POD")
afirmar_igual "cada contenedor declara requests" "$CONTENEDORES" "$(grep -c 'requests:' "$POD")"
afirmar_igual "cada contenedor declara limits" "$CONTENEDORES" "$(grep -c 'limits:' "$POD")"
afirmar_contiene "el agente usa la ServiceAccount sin permisos" "serviceAccountName: jenkins-agente" "$(cat "$POD")"
afirmar_contiene "no se monta el token" "automountServiceAccountToken: false" "$(cat "$POD")"
afirmar_no_contiene "sin hostPath" "hostPath" "$POD_SIN_COMENTARIOS"
afirmar_no_contiene "sin socket de Docker" "docker.sock" "$POD_SIN_COMENTARIOS"
afirmar_no_contiene "ningún contenedor privilegiado" "privileged: true" "$POD_SIN_COMENTARIOS"
afirmar_contiene "grpcurl corre con el usuario del workspace" "runAsUser: 1000" "$(sed -n '/name: grpcurl/,/name: postgres/p' "$POD")"

printf '2. reglas del enunciado\n'
TODO=$(cat "$P5/Jenkinsfile" "$CI"/scripts/*.sh "$POD" "$CI/mapa-servicios.txt")
afirmar_no_contiene "ningún latest" ":latest" "$TODO"
afirmar_no_contiene "sin kubectl en el pipeline" "kubectl" "$(cat "$P5/Jenkinsfile" "$CI"/scripts/*.sh)"
afirmar_contiene "el despliegue usa helm upgrade --install con --atomic literal" "--atomic --wait --timeout 5m" "$(cat "$CI/scripts/desplegar.sh")"
afirmar_contiene "el despliegue pasa el tag con --set-string" "--set-string \"imagen.tag=\$TAG\"" "$(cat "$CI/scripts/desplegar.sh")"
afirmar_contiene "Trivy falla con CRITICAL" "--severity CRITICAL --exit-code 1" "$(cat "$CI/scripts/escanear-imagen.sh")"
afirmar_contiene "Trivy tiene su propio plazo de 10 minutos" "--timeout 10m" "$(cat "$CI/scripts/escanear-imagen.sh")"
afirmar_contiene "Kaniko ignora /product_uuid" "--ignore-path=/product_uuid" "$(cat "$CI/scripts/construir-imagen.sh")"
afirmar_contiene "Kaniko ignora /product_name" "--ignore-path=/product_name" "$(cat "$CI/scripts/construir-imagen.sh")"
afirmar_contiene "el stage de escaneo tiene un plazo de 20 minutos" "timeout(time: 20, unit: 'MINUTES')" "$(sed -n "/stage('Escaneo')/,/stage('Aprobación')/p" "$P5/Jenkinsfile")"
afirmar_contiene "Trivy 0.77.0 fijada por digest" "aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36" "$(cat "$POD")"
afirmar_no_contiene "ninguna Trivy 0.69 en el pod" "trivy:0.69" "$POD_SIN_COMENTARIOS"
afirmar_contiene "el Jenkinsfile usa el input de main" "input message" "$(cat "$P5/Jenkinsfile")"
afirmar_contiene "la aprobación tiene 30 minutos" "time: 30, unit: 'MINUTES'" "$(cat "$P5/Jenkinsfile")"
afirmar_no_contiene "sin docker build ni docker push" "docker build" "$TODO"
afirmar_no_contiene "ningún set -x" "set -x" "$(cat "$CI"/scripts/*.sh)"

printf '3. mapa de servicios\n'
afirmar_igual "cada línea tiene 16 campos" "" "$(awk -F'|' '!/^#/ && NF != 16 {print $1}' "$CI/mapa-servicios.txt")"
afirmar_igual "los comandos no usan la barra vertical" "" "$(awk -F'|' '!/^#/ && NF > 16 {print $1}' "$CI/mapa-servicios.txt")"

printf '4. secretos\n'
afirmar_no_contiene "ningún token de GitHub" "ghp_" "$TODO"
afirmar_no_contiene "ninguna llave privada" "BEGIN PRIVATE KEY" "$TODO"

terminar prueba-repositorio
