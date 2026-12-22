#!/bin/sh
set -eu
. "$(dirname "$0")/lib-comun.sh"

# entorno_compilacion apunta las cachés de Maven y de Go a la carpeta de cachés del workspace
entorno_compilacion() {
    export MAVEN_ARGS="-Dmaven.repo.local=$P5_CACHE/m2"
    export GOPATH="$P5_CACHE/go"
    export GOCACHE="$P5_CACHE/go-build"
    export GOFLAGS=-buildvcs=false
    export GOTOOLCHAIN=local
}

# esperar_postgres espera hasta un minuto a que el PostgreSQL del pod acepte conexiones
esperar_postgres() {
    ep_host=${BD_PRUEBA_HOST:-}
    ep_puerto=${BD_PRUEBA_PUERTO:-5432}
    [ -n "$ep_host" ] || return 0
    command -v bash >/dev/null 2>&1 || { aviso "no hay bash para esperar a PostgreSQL"; return 0; }
    ep_intento=0
    while [ "$ep_intento" -lt 30 ]; do
        if bash -c "exec 3<>/dev/tcp/$ep_host/$ep_puerto" 2>/dev/null; then
            info "PostgreSQL de pruebas disponible en $ep_host:$ep_puerto"
            return 0
        fi
        ep_intento=$((ep_intento + 1))
        sleep 2
    done
    aviso "PostgreSQL de pruebas no respondió en $ep_host:$ep_puerto; las pruebas que lo necesiten se omitirán o fallarán"
}

# recorrer_patrones imprime los archivos que cumplen cada patrón de una lista separada por comas
recorrer_patrones() {
    rp_resto=$1
    while [ -n "$rp_resto" ]; do
        rp_patron=${rp_resto%%,*}
        case $rp_resto in
            *,*) rp_resto=${rp_resto#*,} ;;
            *) rp_resto= ;;
        esac
        for rp_archivo in $rp_patron; do
            [ -f "$rp_archivo" ] && printf '%s\n' "$rp_archivo"
        done
    done
    return 0
}

# limpiar_reportes borra los reportes JUnit anteriores del servicio para no mezclar corridas
limpiar_reportes() {
    for lr_archivo in $(recorrer_patrones "$SVC_JUNIT"); do
        rm -f "$lr_archivo"
    done
    rm -rf "$P5_SALIDA/junit/$SVC_NOMBRE-$1"
}

# recolectar_reportes copia los reportes JUnit del servicio a la carpeta que publica Jenkins
recolectar_reportes() {
    rr_destino=$P5_SALIDA/junit/$SVC_NOMBRE-$1
    mkdir -p "$rr_destino"
    for rr_archivo in $(recorrer_patrones "$SVC_JUNIT"); do
        cp "$rr_archivo" "$rr_destino/"
    done
}

# contar_reportes suma pruebas, fallas, errores y omitidas de los reportes JUnit de una carpeta
contar_reportes() {
    find "$1" -name '*.xml' -exec cat {} + 2>/dev/null | tr '\n\r\t' '   ' | grep -o '<testsuite[[:space:]][^>]*>' | awk '
        function atributo(nombre,    r) {
            if (match($0, nombre "=\"[0-9]+\"")) {
                r = substr($0, RSTART + length(nombre) + 2, RLENGTH - length(nombre) - 3)
                return r + 0
            }
            return 0
        }
        { t += atributo("tests"); f += atributo("failures"); e += atributo("errors"); s += atributo("skipped") }
        END { printf "%d %d %d %d\n", t, f, e, s }'
}

# registrar_resultado guarda en el estado del servicio el resultado de una fase de pruebas
registrar_resultado() {
    estado_guardar "$SVC_NOMBRE" "$1_RESULTADO" "$2"
    estado_guardar "$SVC_NOMBRE" "$1_TESTS" "$3"
    estado_guardar "$SVC_NOMBRE" "$1_FALLAS" "$4"
    estado_guardar "$SVC_NOMBRE" "$1_OMITIDAS" "$5"
    estado_guardar "$SVC_NOMBRE" "$1_SEGUNDOS" "$6"
}

# main ejecuta una fase (compilar, unitarias o integracion) de un servicio y publica sus reportes
main() {
    [ $# -eq 2 ] || fallar "uso: ejecutar-pruebas.sh compilar|unitarias|integracion SERVICIO"
    fase=$1
    cargar_servicio "$2"
    preparar_salida
    entorno_compilacion
    case $fase in
        compilar) comando=$SVC_BUILD; clave=COMPILACION ;;
        unitarias) comando=$SVC_UNITARIAS; clave=UNITARIAS ;;
        integracion) comando=$SVC_INTEGRACION; clave=INTEGRACION ;;
        *) fallar "fase desconocida '$fase'" ;;
    esac
    [ -n "$comando" ] && [ "$comando" != "-" ] || fallar "el mapa no define el comando de $fase para $SVC_NOMBRE"
    cd "$P5_RAIZ"
    info "== $SVC_NOMBRE: $fase"
    inicio=$(ahora)
    if [ "$fase" = compilar ]; then
        codigo=0
        sh -c "$comando" || codigo=$?
        registrar_resultado "$clave" "$([ "$codigo" -eq 0 ] && echo ok || echo falla)" 0 0 0 "$(($(ahora) - inicio))"
        [ "$codigo" -eq 0 ] || fallar "la compilación de $SVC_NOMBRE falló (código $codigo)"
        return 0
    fi
    [ "$fase" = integracion ] && esperar_postgres
    limpiar_reportes "$fase"
    codigo=0
    if [ "$SVC_LENGUAJE" = go ]; then
        registro=$(mktemp)
        sh -c "$comando" >"$registro" 2>&1 || codigo=$?
        cat "$registro"
        mkdir -p "$P5_SALIDA/junit/$SVC_NOMBRE-$fase"
        sh "$P5_DIR_SCRIPTS/go-a-junit.sh" <"$registro" >"$P5_SALIDA/junit/$SVC_NOMBRE-$fase/$SVC_NOMBRE.xml"
        rm -f "$registro"
    else
        sh -c "$comando" || codigo=$?
        recolectar_reportes "$fase"
    fi
    cuentas=$(contar_reportes "$P5_SALIDA/junit/$SVC_NOMBRE-$fase")
    total=${cuentas%% *}
    resto=${cuentas#* }
    fallas=${resto%% *}
    resto=${resto#* }
    errores=${resto%% *}
    omitidas=${resto#* }
    malas=$((fallas + errores))
    duracion=$(($(ahora) - inicio))
    info "$SVC_NOMBRE $fase: $total pruebas, $malas con falla, $omitidas omitidas"
    if [ "$total" -eq 0 ]; then
        registrar_resultado "$clave" falla 0 0 0 "$duracion"
        fallar "$fase de $SVC_NOMBRE no produjo ningún reporte JUnit con pruebas"
    fi
    if [ "$codigo" -ne 0 ] || [ "$malas" -gt 0 ]; then
        registrar_resultado "$clave" falla "$total" "$malas" "$omitidas" "$duracion"
        fallar "$fase de $SVC_NOMBRE falló (código $codigo, $malas pruebas con falla)"
    fi
    if [ "$fase" = integracion ] && [ "$((total - omitidas))" -le 0 ]; then
        registrar_resultado "$clave" sin_ejecutar "$total" 0 "$omitidas" "$duracion"
        if [ "${INTEGRACION_EXIGIR_EJECUCION:-0}" = 1 ]; then
            fallar "la integración de $SVC_NOMBRE omitió todas sus pruebas ($omitidas)"
        fi
        aviso "la integración de $SVC_NOMBRE omitió todas sus pruebas ($omitidas): sin Docker no corren; ver INTEGRACION_EXIGIR_EJECUCION"
        return 0
    fi
    registrar_resultado "$clave" ok "$total" 0 "$omitidas" "$duracion"
}

main "$@"
