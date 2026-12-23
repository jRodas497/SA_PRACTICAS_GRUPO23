#!/bin/sh
set +x
set -eu
. "$(dirname "$0")/lib-comun.sh"

# validar_ambiente termina con error si el ambiente no es staging o produccion
validar_ambiente() {
    case $1 in
        staging | produccion) ;;
        *) fallar "ambiente '$1' no permitido: solo staging o produccion" ;;
    esac
}

# verificar_kubeconfig exige un kubeconfig que apunte a la dirección interna del API y no a un equipo local
verificar_kubeconfig() {
    [ -n "${KUBECONFIG:-}" ] && [ -f "$KUBECONFIG" ] || fallar "falta el kubeconfig de despliegue (variable KUBECONFIG con la ruta del archivo)"
    servidor=$(sed -n 's/^[[:space:]]*server:[[:space:]]*//p' "$KUBECONFIG" | head -n 1 | tr -d '"')
    [ -n "$servidor" ] || fallar "el kubeconfig no define server"
    case $servidor in
        *127.0.0.1* | *localhost* | *0.0.0.0* | *"[::1]"*)
            fallar "el kubeconfig apunta a $servidor, que no sirve desde un pod; debe usar la dirección interna del API, por ejemplo https://kubernetes.default.svc"
            ;;
    esac
    info "kubeconfig: API en $servidor"
}

# con_valores ejecuta el comando recibido agregándole los archivos de values y los valores de la imagen del release
con_valores() {
    cv_ambiente=$1
    shift
    "$@" -f "$P5_RAIZ/$SVC_VALUES/comun.yaml" -f "$P5_RAIZ/$SVC_VALUES/values-$cv_ambiente.yaml" \
        --set-string "imagen.repositorio=$IMG_REPO" --set-string "imagen.tag=$TAG" --set-string "imagen.digest=$DIGEST"
}

# validar_release corre helm lint y helm template del release exacto que se va a desplegar
validar_release() {
    con_valores "$1" helm lint --strict "$P5_RAIZ/$SVC_CHART" >/dev/null || fallar "helm lint falló para $SVC_RELEASE en $1"
    con_valores "$1" helm template "$SVC_RELEASE" "$P5_RAIZ/$SVC_CHART" -n "$1" >/dev/null || fallar "helm template falló para $SVC_RELEASE en $1"
    info "$SVC_RELEASE: helm lint y helm template correctos con el tag $TAG"
}

# main valida, despliega con Helm y guarda las revisiones previa y nueva del release
main() {
    [ $# -eq 2 ] || fallar "uso: desplegar.sh SERVICIO AMBIENTE"
    cargar_servicio "$1"
    ambiente=$2
    validar_ambiente "$ambiente"
    exigir_variables TAG
    validar_tag "$TAG"
    preparar_salida
    calcular_imagen
    verificar_kubeconfig
    DIGEST=$(estado_leer "$SVC_NOMBRE" DIGEST)
    validar_digest "$DIGEST"
    estado_guardar "$SVC_NOMBRE" NAMESPACE "$ambiente"

    estado=0
    actual=$(consultar_digest "$IMG_HOST" "$IMG_RUTA" "$TAG") || estado=$?
    [ "$estado" -eq 0 ] || fallar "el tag $TAG de $IMG_REPO no se puede consultar antes de desplegar (código $estado)"
    if [ "$actual" != "$DIGEST" ]; then
        fallar "el tag $TAG apunta a $actual y la imagen escaneada es $DIGEST; no se despliega"
    fi
    info "$SVC_NOMBRE: el tag $TAG sigue apuntando a la imagen escaneada ($DIGEST)"

    validar_release "$ambiente"

    historial=$(leer_historial "$ambiente")
    previa=$(printf '%s\n' "$historial" | revision_sana)
    if [ -z "$historial" ]; then
        estado_guardar "$SVC_NOMBRE" PRIMERA_INSTALACION si
        info "$SVC_RELEASE: no hay revisión previa en $ambiente; es una primera instalación"
    elif [ -n "$previa" ]; then
        estado_guardar "$SVC_NOMBRE" PRIMERA_INSTALACION no
        info "$SVC_RELEASE: última revisión sana en $ambiente: $previa"
    else
        estado_guardar "$SVC_NOMBRE" PRIMERA_INSTALACION no
        info "$SVC_RELEASE: hay historial en $ambiente pero ninguna revisión sana; si el smoke falla no se revierte nada"
    fi
    estado_guardar "$SVC_NOMBRE" REVISION_PREVIA "$previa"

    inicio=$(ahora)
    codigo=0
    info "$SVC_RELEASE: helm upgrade --install en $ambiente con la imagen $IMG_REPO:$TAG"
    con_valores "$ambiente" helm upgrade --install "$SVC_RELEASE" "$P5_RAIZ/$SVC_CHART" -n "$ambiente" \
        --description "commit $TAG" --atomic --wait --timeout 5m || codigo=$?
    estado_guardar "$SVC_NOMBRE" DESPLIEGUE_SEGUNDOS "$(($(ahora) - inicio))"
    if [ "$codigo" -ne 0 ]; then
        estado_guardar "$SVC_NOMBRE" DESPLIEGUE_RESULTADO falla
        fallar "helm upgrade de $SVC_RELEASE terminó con código $codigo; --atomic ya revirtió el release"
    fi
    historial=$(leer_historial "$ambiente")
    nueva=$(printf '%s\n' "$historial" | revision_sana)
    descripcion=$(printf '%s\n' "$historial" | awk -F'\t' -v r="$nueva" '$1 == r {print $3}')
    estado_guardar "$SVC_NOMBRE" REVISION_NUEVA "$nueva"
    estado_guardar "$SVC_NOMBRE" DESCRIPCION "$descripcion"
    estado_guardar "$SVC_NOMBRE" DESPLIEGUE_RESULTADO ok
    info "$SVC_RELEASE: desplegado en $ambiente, revisión $nueva ($descripcion)"
}

main "$@"
