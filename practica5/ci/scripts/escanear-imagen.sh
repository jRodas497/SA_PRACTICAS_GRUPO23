#!/bin/sh
set +x
set -eu
. "$(dirname "$0")/lib-comun.sh"

# contar_criticas cuenta las vulnerabilidades CRITICAL del reporte JSON de Trivy
contar_criticas() {
    tr -d '\n\r\t ' <"$1" | grep -o '"Severity":"CRITICAL"' | wc -l | tr -d ' '
}

# digests_escaneados imprime los digests de repositorio que Trivy anotó en el reporte
digests_escaneados() {
    tr -d '\n\r\t ' <"$1" | sed -n 's/.*"RepoDigests":\[\([^]]*\)\].*/\1/p'
}

# main escanea la imagen publicada por su digest y falla si hay vulnerabilidades CRITICAL o si el digest escaneado no coincide
main() {
    [ $# -eq 1 ] || fallar "uso: escanear-imagen.sh SERVICIO"
    cargar_servicio "$1"
    preparar_salida
    imagen=$(estado_leer "$SVC_NOMBRE" IMAGEN)
    digest=$(estado_leer "$SVC_NOMBRE" DIGEST)
    [ -n "$imagen" ] || fallar "no hay imagen guardada para $SVC_NOMBRE; falta la etapa de imagen"
    validar_digest "$digest"
    reporte=$P5_SALIDA/trivy-$SVC_NOMBRE.json
    tabla=$P5_SALIDA/trivy-$SVC_NOMBRE.txt
    rm -f "$reporte" "$tabla"
    mkdir -p "$P5_CACHE/trivy"
    export TRIVY_CACHE_DIR="$P5_CACHE/trivy"
    if [ -n "${REG_USUARIO:-}" ] && [ -n "${REG_TOKEN:-}" ]; then
        export TRIVY_USERNAME="$REG_USUARIO"
        export TRIVY_PASSWORD="$REG_TOKEN"
    fi
    trivy=${P5_TRIVY:-trivy}
    set -- image --severity CRITICAL --exit-code 1 --timeout 10m --no-progress --scanners vuln --skip-version-check --image-src remote --format json --output "$reporte"
    if [ "${P5_REGISTRO_INSEGURO:-0}" = 1 ]; then
        set -- "$@" --insecure
    fi
    inicio=$(ahora)
    info "$SVC_NOMBRE: Trivy escanea $imagen@$digest (solo CRITICAL)"
    codigo=0
    "$trivy" "$@" "$imagen@$digest" || codigo=$?
    estado_guardar "$SVC_NOMBRE" ESCANEO_SEGUNDOS "$(($(ahora) - inicio))"
    [ -s "$reporte" ] || fallar "Trivy no generó el reporte (código $codigo); revisar la descarga de la base de vulnerabilidades y el acceso al registro"
    "$trivy" convert --format table --severity CRITICAL --output "$tabla" "$reporte" >/dev/null 2>&1 || true
    [ ! -s "$tabla" ] || cat "$tabla"
    criticas=$(contar_criticas "$reporte")
    estado_guardar "$SVC_NOMBRE" CRITICAS "$criticas"
    if [ "$criticas" -gt 0 ]; then
        estado_guardar "$SVC_NOMBRE" ESCANEO_RESULTADO criticas
        fallar "$SVC_NOMBRE tiene $criticas vulnerabilidades CRITICAL; la imagen $imagen@$digest queda publicada pero no se despliega"
    fi
    [ "$codigo" -eq 0 ] || fallar "Trivy terminó con código $codigo sin reportar vulnerabilidades CRITICAL"
    escaneados=$(digests_escaneados "$reporte")
    case $escaneados in
        *"@$digest"*) ;;
        *)
            estado_guardar "$SVC_NOMBRE" ESCANEO_RESULTADO digest_distinto
            fallar "Trivy escaneó [$escaneados] y se esperaba $digest; no se continúa"
            ;;
    esac
    estado_guardar "$SVC_NOMBRE" DIGEST_ESCANEADO "$digest"
    estado_guardar "$SVC_NOMBRE" ESCANEO_RESULTADO ok
    info "$SVC_NOMBRE: sin vulnerabilidades CRITICAL y el digest escaneado coincide con el publicado"
}

main "$@"
