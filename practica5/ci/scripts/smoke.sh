#!/bin/sh
set +x
set -eu
. "$(dirname "$0")/lib-comun.sh"

# main consulta el health check del servicio con grpcurl, con reintentos acotados, y éxito solo si responde SERVING
main() {
    [ $# -ge 2 ] || fallar "uso: smoke.sh SERVICIO AMBIENTE [PREFIJO_DE_ESTADO]"
    cargar_servicio "$1"
    ambiente=$2
    prefijo=${3:-SMOKE}
    case $ambiente in
        staging | produccion) ;;
        *) fallar "ambiente '$ambiente' no permitido: solo staging o produccion" ;;
    esac
    preparar_salida
    direccion=$SVC_RELEASE.$ambiente.svc.cluster.local:$SVC_PUERTO
    proto=$P5_RAIZ/practica5/ci/proto
    intentos=${SMOKE_INTENTOS:-12}
    pausa=${SMOKE_PAUSA:-5}
    inicio=$(ahora)
    intento=0
    while [ "$intento" -lt "$intentos" ]; do
        intento=$((intento + 1))
        respuesta=$(grpcurl -plaintext -connect-timeout 3 -max-time 5 -import-path "$proto" -proto health.proto \
            -d "{\"service\":\"$SVC_HEALTH\"}" "$direccion" grpc.health.v1.Health/Check 2>&1) || respuesta="error: $respuesta"
        resumen=$(printf '%s' "$respuesta" | tr -s '\n\t ' ' ')
        if printf '%s' "$respuesta" | tr -d '\n\t ' | grep -q '"status":"SERVING"'; then
            info "$SVC_NOMBRE: $direccion respondió SERVING (intento $intento de $intentos)"
            estado_guardar "$SVC_NOMBRE" "${prefijo}_RESULTADO" ok
            estado_guardar "$SVC_NOMBRE" "${prefijo}_INTENTOS" "$intento"
            estado_guardar "$SVC_NOMBRE" "${prefijo}_SEGUNDOS" "$(($(ahora) - inicio))"
            return 0
        fi
        info "$SVC_NOMBRE: intento $intento de $intentos sin SERVING: $resumen"
        [ "$intento" -lt "$intentos" ] && sleep "$pausa"
    done
    estado_guardar "$SVC_NOMBRE" "${prefijo}_RESULTADO" falla
    estado_guardar "$SVC_NOMBRE" "${prefijo}_INTENTOS" "$intento"
    estado_guardar "$SVC_NOMBRE" "${prefijo}_SEGUNDOS" "$(($(ahora) - inicio))"
    fallar "el smoke de $SVC_NOMBRE en $ambiente no obtuvo SERVING tras $intentos intentos"
}

main "$@"
