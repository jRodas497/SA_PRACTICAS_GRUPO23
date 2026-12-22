#!/bin/sh
set -eu
. "$(dirname "$0")/lib-comun.sh"

# texto imprime una clave de estado como cadena JSON, o null si no tiene valor
texto() {
    tx_valor=$(estado_leer "$1" "$2")
    if [ -n "$tx_valor" ]; then
        printf '"%s"' "$(json_escapar "$tx_valor")"
    else
        printf 'null'
    fi
}

# numero imprime una clave de estado como número JSON, o null si no es un número
numero() {
    nu_valor=$(estado_leer "$1" "$2")
    case $nu_valor in
        '' | *[!0-9]*) printf 'null' ;;
        *) printf '%s' "$nu_valor" ;;
    esac
}

# bloque_pruebas imprime el resultado de una fase de pruebas del servicio como objeto JSON
bloque_pruebas() {
    printf '{"resultado": %s, "pruebas": %s, "fallas": %s, "omitidas": %s, "segundos": %s}' \
        "$(texto "$1" "$2_RESULTADO")" "$(numero "$1" "$2_TESTS")" "$(numero "$1" "$2_FALLAS")" \
        "$(numero "$1" "$2_OMITIDAS")" "$(numero "$1" "$2_SEGUNDOS")"
}

# bloque_servicio imprime la evidencia de un servicio como objeto JSON
bloque_servicio() {
    bs_razon=$(awk -F'|' -v n="$1" '$1 == n {print $2; exit}' "$P5_SALIDA/afectados.txt" 2>/dev/null || true)
    printf '    {\n'
    printf '      "servicio": "%s",\n' "$1"
    printf '      "razon": "%s",\n' "$(json_escapar "$bs_razon")"
    printf '      "imagen": %s,\n' "$(texto "$1" IMAGEN)"
    printf '      "tag": %s,\n' "$(texto "$1" TAG)"
    printf '      "digest": %s,\n' "$(texto "$1" DIGEST)"
    printf '      "imagen_reutilizada": %s,\n' "$(texto "$1" REUTILIZADA)"
    printf '      "namespace": %s,\n' "$(texto "$1" NAMESPACE)"
    printf '      "revision_previa": %s,\n' "$(texto "$1" REVISION_PREVIA)"
    printf '      "primera_instalacion": %s,\n' "$(texto "$1" PRIMERA_INSTALACION)"
    printf '      "revision_nueva": %s,\n' "$(texto "$1" REVISION_NUEVA)"
    printf '      "descripcion_revision": %s,\n' "$(texto "$1" DESCRIPCION)"
    printf '      "compilacion": %s,\n' "$(texto "$1" COMPILACION_RESULTADO)"
    printf '      "pruebas_unitarias": %s,\n' "$(bloque_pruebas "$1" UNITARIAS)"
    printf '      "pruebas_integracion": %s,\n' "$(bloque_pruebas "$1" INTEGRACION)"
    printf '      "escaneo": {"resultado": %s, "criticas": %s, "digest_escaneado": %s, "segundos": %s},\n' \
        "$(texto "$1" ESCANEO_RESULTADO)" "$(numero "$1" CRITICAS)" "$(texto "$1" DIGEST_ESCANEADO)" "$(numero "$1" ESCANEO_SEGUNDOS)"
    printf '      "digests": {"archivo_kaniko": %s, "registro": %s, "escaneado": %s, "helm": %s},\n' \
        "$(texto "$1" DIGEST_ARCHIVO)" "$(texto "$1" DIGEST_REGISTRO)" "$(texto "$1" DIGEST_ESCANEADO)" "$(texto "$1" DIGEST)"
    printf '      "despliegue": {"resultado": %s, "segundos": %s},\n' "$(texto "$1" DESPLIEGUE_RESULTADO)" "$(numero "$1" DESPLIEGUE_SEGUNDOS)"
    printf '      "smoke": {"resultado": %s, "intentos": %s, "segundos": %s},\n' \
        "$(texto "$1" SMOKE_RESULTADO)" "$(numero "$1" SMOKE_INTENTOS)" "$(numero "$1" SMOKE_SEGUNDOS)"
    printf '      "rollback": {"accion": %s, "revision": %s, "revision_nueva": %s, "smoke_posterior": %s},\n' \
        "$(texto "$1" ROLLBACK)" "$(texto "$1" ROLLBACK_REVISION)" "$(texto "$1" ROLLBACK_REVISION_NUEVA)" "$(texto "$1" SMOKE_ROLLBACK_RESULTADO)"
    printf '      "construccion_segundos": %s\n' "$(numero "$1" CONSTRUCCION_SEGUNDOS)"
    printf '    }'
}

# generar escribe evidencia.json con los datos de la ejecución y el resultado recibido
generar() {
    ge_fin=$(ahora)
    ge_inicio=$(estado_leer global INICIO)
    ge_duracion=null
    [ -n "$ge_inicio" ] && ge_duracion=$((ge_fin - ge_inicio))
    ge_archivo=$P5_SALIDA/evidencia.json
    {
        printf '{\n'
        printf '  "rama": %s,\n' "$(texto global RAMA)"
        printf '  "commit": %s,\n' "$(texto global COMMIT)"
        printf '  "tag": %s,\n' "$(texto global TAG)"
        printf '  "ambiente": %s,\n' "$(texto global AMBIENTE)"
        printf '  "base_de_comparacion": %s,\n' "$(texto global BASE)"
        printf '  "resultado": "%s",\n' "$(json_escapar "$1")"
        printf '  "build": %s,\n' "$(numero global BUILD)"
        printf '  "duracion_segundos": %s,\n' "$ge_duracion"
        printf '  "servicios_afectados": [\n'
        ge_primero=1
        if [ -s "$P5_SALIDA/afectados.txt" ]; then
            while IFS='|' read -r ge_servicio _; do
                [ "$ge_primero" = 1 ] || printf ',\n'
                ge_primero=0
                bloque_servicio "$ge_servicio"
            done <"$P5_SALIDA/afectados.txt"
        fi
        printf '\n  ]\n}\n'
    } >"$ge_archivo"
    info "evidencia escrita en $ge_archivo"
}

# main atiende el subcomando global (guarda un dato de la ejecución) o generar (escribe evidencia.json)
main() {
    preparar_salida
    case ${1:-} in
        global)
            [ $# -eq 3 ] || fallar "uso: evidencia.sh global CLAVE VALOR"
            estado_guardar global "$2" "$3"
            ;;
        generar) generar "${2:-DESCONOCIDO}" ;;
        *) fallar "uso: evidencia.sh global CLAVE VALOR | generar RESULTADO" ;;
    esac
}

main "$@"
