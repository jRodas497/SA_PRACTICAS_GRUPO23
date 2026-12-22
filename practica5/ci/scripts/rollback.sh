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

# automatico vuelve a la revisión sana anterior, o desinstala si el release era una primera instalación
automatico() {
    ambiente=$2
    previa=$(estado_leer "$SVC_NOMBRE" REVISION_PREVIA)
    primera=$(estado_leer "$SVC_NOMBRE" PRIMERA_INSTALACION)
    if [ -n "$previa" ]; then
        info "$SVC_RELEASE: helm rollback a la revisión $previa en $ambiente"
        helm rollback "$SVC_RELEASE" "$previa" -n "$ambiente" --wait --timeout 5m
        historial=$(leer_historial "$ambiente")
        nueva=$(printf '%s\n' "$historial" | revision_sana)
        estado_guardar "$SVC_NOMBRE" ROLLBACK revision
        estado_guardar "$SVC_NOMBRE" ROLLBACK_REVISION "$previa"
        estado_guardar "$SVC_NOMBRE" ROLLBACK_REVISION_NUEVA "$nueva"
        info "$SVC_RELEASE: vuelto a la revisión $previa; la revisión activa ahora es la $nueva"
    elif [ "$primera" = si ]; then
        info "$SVC_RELEASE: primera instalación sin revisión previa; se desinstala para dejar $ambiente limpio"
        helm uninstall "$SVC_RELEASE" -n "$ambiente" --wait --timeout 5m
        estado_guardar "$SVC_NOMBRE" ROLLBACK desinstalado
        info "$SVC_RELEASE: desinstalado de $ambiente"
    else
        fallar "no hay datos de la revisión previa de $SVC_RELEASE; no se revierte nada"
    fi
}

# manual muestra el historial y vuelve a la revisión indicada, o a la última superseded anterior a la activa si no se indica
manual() {
    ambiente=$2
    destino=${3:-}
    historial=$(leer_historial "$ambiente")
    printf '%s\n' "$historial" >"$P5_SALIDA/historial-$SVC_NOMBRE.tsv"
    info "Historial de $SVC_RELEASE en $ambiente (revisión, estado, descripción):"
    cat "$P5_SALIDA/historial-$SVC_NOMBRE.tsv"
    if [ -z "$destino" ]; then
        activa=$(revision_sana <"$P5_SALIDA/historial-$SVC_NOMBRE.tsv")
        [ -n "$activa" ] || fallar "no hay una revisión deployed en el historial"
        destino=$(awk -F'\t' -v a="$activa" '$2 == "superseded" && ($1 + 0) < (a + 0) && ($1 + 0) > mayor { mayor = $1 + 0 } END { if (mayor > 0) print mayor }' "$P5_SALIDA/historial-$SVC_NOMBRE.tsv")
        [ -n "$destino" ] || fallar "no hay una revisión anterior sana para volver; indicar la revisión como tercer argumento"
        info "Sin revisión indicada: se vuelve a la $destino, la última sana anterior a la $activa"
    fi
    helm rollback "$SVC_RELEASE" "$destino" -n "$ambiente" --wait --timeout 5m
    info "$SVC_RELEASE: rollback a la revisión $destino completado; comprobar con helm history $SVC_RELEASE -n $ambiente"
}

# main atiende el modo automatico o manual sobre un servicio y un ambiente
main() {
    [ $# -ge 3 ] || fallar "uso: rollback.sh automatico|manual SERVICIO AMBIENTE [REVISION]"
    modo=$1
    cargar_servicio "$2"
    validar_ambiente "$3"
    preparar_salida
    [ -n "${KUBECONFIG:-}" ] || fallar "falta KUBECONFIG"
    case $modo in
        automatico) automatico "$SVC_NOMBRE" "$3" ;;
        manual) manual "$SVC_NOMBRE" "$3" "${4:-}" ;;
        *) fallar "modo desconocido '$modo'" ;;
    esac
}

main "$@"
