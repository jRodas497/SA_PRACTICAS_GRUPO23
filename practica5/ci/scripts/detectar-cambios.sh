#!/bin/sh
set -eu
. "$(dirname "$0")/lib-comun.sh"

# commit_existe indica si el objeto recibido es un commit presente en el repositorio
commit_existe() {
    [ -n "$1" ] && git cat-file -e "$1^{commit}" 2>/dev/null
}

# elegir_base imprime el commit contra el que se compara HEAD y su origen separados por barra vertical, o nada si no hay base fiable
elegir_base() {
    eb_previo=${GIT_PREVIOUS_SUCCESSFUL_COMMIT:-}
    if commit_existe "$eb_previo"; then
        printf '%s|último commit construido con éxito\n' "$eb_previo"
        return 0
    fi
    eb_rama=${BRANCH_NAME:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)}
    case $eb_rama in
        develop | main) return 0 ;;
    esac
    eb_destino=${CHANGE_TARGET:-develop}
    for eb_ref in "origin/$eb_destino" "$eb_destino"; do
        if git rev-parse --verify --quiet "$eb_ref^{commit}" >/dev/null; then
            eb_comun=$(git merge-base "$eb_ref" HEAD 2>/dev/null || true)
            if [ -n "$eb_comun" ]; then
                printf '%s|punto de partida de la rama respecto de %s\n' "$eb_comun" "$eb_ref"
                return 0
            fi
        fi
    done
}

# bajo_ruta indica si el archivo es la ruta recibida o está dentro de ella
bajo_ruta() {
    case $1 in
        "$2" | "$2"/*) return 0 ;;
    esac
    return 1
}

# es_documentacion indica si el archivo es un .md o está dentro de practica5/docs
es_documentacion() {
    case $1 in
        *.md | practica5/docs/*) return 0 ;;
    esac
    return 1
}

# clasificar imprime una línea por efecto del archivo: T para todos los servicios, S y el nombre para uno, N para ninguno
clasificar() {
    cl_archivo=$1
    case $cl_archivo in
        practica5/*) ;;
        *)
            printf 'N\tfuera de practica5\n'
            return 0
            ;;
    esac
    if es_documentacion "$cl_archivo"; then
        printf 'N\tdocumentación\n'
        return 0
    fi
    case $cl_archivo in
        practica5/ci/pruebas/* | practica5/ci/salida/* | practica5/ci/cache/* | practica5/ci/.gitignore | practica5/ci/.shellcheckrc)
            printf 'N\tpruebas del pipeline\n'
            return 0
            ;;
        practica5/Jenkinsfile | practica5/ci/*)
            printf 'T\tcambió el pipeline\n'
            return 0
            ;;
        practica5/scripts/* | practica5/infra/* | practica5/helm/base-datos/*)
            printf 'N\tplataforma\n'
            return 0
            ;;
        practica5/helm/ticketera-servicio/*)
            printf 'T\tcambió el chart común\n'
            return 0
            ;;
    esac
    cl_encontrado=0
    while IFS='|' read -r cl_nombre cl_fuentes cl_compartidas cl_values; do
        if bajo_ruta "$cl_archivo" "$cl_fuentes"; then
            printf 'S\t%s\tcambió su código\n' "$cl_nombre"
            cl_encontrado=1
        elif bajo_ruta "$cl_archivo" "$cl_values"; then
            printf 'S\t%s\tcambió su chart o sus values\n' "$cl_nombre"
            cl_encontrado=1
        else
            cl_resto=$cl_compartidas
            while [ -n "$cl_resto" ]; do
                cl_ruta=${cl_resto%%,*}
                case $cl_resto in
                    *,*) cl_resto=${cl_resto#*,} ;;
                    *) cl_resto= ;;
                esac
                if bajo_ruta "$cl_archivo" "$cl_ruta"; then
                    printf 'S\t%s\tcambió una ruta compartida\n' "$cl_nombre"
                    cl_encontrado=1
                    break
                fi
            done
        fi
    done <"$DC_SERVICIOS"
    [ "$cl_encontrado" = 1 ] || printf 'N\tsin servicio asociado\n'
}

# razon_de resume por qué se afecta un servicio: la primera causa y cuántos archivos más la comparten
razon_de() {
    rd_total=$(grep -c "^$1	" "$DC_AFECTADOS" || true)
    rd_primera=$(grep "^$1	" "$DC_AFECTADOS" | head -n 1)
    rd_motivo=$(printf '%s\n' "$rd_primera" | cut -f3)
    rd_archivo=$(printf '%s\n' "$rd_primera" | cut -f2)
    if [ "$rd_total" -gt 1 ]; then
        printf '%s (%s y %s archivos más)' "$rd_motivo" "$rd_archivo" "$((rd_total - 1))"
    else
        printf '%s (%s)' "$rd_motivo" "$rd_archivo"
    fi
}

# afectar_todos marca todos los servicios como afectados por un mismo motivo
afectar_todos() {
    for at_servicio in $(listar_servicios); do
        printf '%s|%s\n' "$at_servicio" "$1" >>"$P5_SALIDA/afectados.txt"
    done
}

# main decide qué servicios se construyen y deja la lista y sus razones en la carpeta de salida
main() {
    preparar_salida
    : >"$P5_SALIDA/afectados.txt"
    cd "$P5_RAIZ"
    git rev-parse --git-dir >/dev/null 2>&1 || fallar "$P5_RAIZ no es un repositorio git"
    DC_TMP=$(mktemp -d)
    trap 'rm -rf "$DC_TMP"' EXIT
    DC_SERVICIOS=$DC_TMP/servicios.txt
    DC_AFECTADOS=$DC_TMP/afectados.tsv
    : >"$DC_AFECTADOS"
    awk -F'|' '!/^[[:space:]]*#/ && NF >= 16 {print $1 "|" $3 "|" $4 "|" $13}' "$P5_MAPA" >"$DC_SERVICIOS"

    if [ "${P5_FORZAR_TODO:-0}" = 1 ]; then
        info "base: ninguna (reconstrucción forzada)"
        afectar_todos "reconstrucción forzada"
        estado_guardar global BASE "forzada"
        informar
        return 0
    fi

    DC_BASE_LINEA=$(elegir_base)
    if [ -z "$DC_BASE_LINEA" ]; then
        info "base: ninguna fiable; se construyen todos los servicios"
        afectar_todos "sin base fiable para comparar"
        estado_guardar global BASE "ninguna"
        informar
        return 0
    fi
    DC_BASE=${DC_BASE_LINEA%%|*}
    info "base: $DC_BASE (${DC_BASE_LINEA#*|})"
    estado_guardar global BASE "$DC_BASE"

    git -c core.quotepath=false diff --name-only --no-renames "$DC_BASE" HEAD >"$DC_TMP/archivos.txt"
    info "archivos cambiados entre la base y HEAD: $(wc -l <"$DC_TMP/archivos.txt" | tr -d ' ')"
    DC_TODOS=
    while IFS= read -r dc_archivo; do
        [ -n "$dc_archivo" ] || continue
        clasificar "$dc_archivo" >"$DC_TMP/efectos.txt"
        while IFS='	' read -r dc_tipo dc_a dc_b; do
            case $dc_tipo in
                T) [ -n "$DC_TODOS" ] || DC_TODOS="$dc_a ($dc_archivo)" ;;
                S) printf '%s\t%s\t%s\n' "$dc_a" "$dc_archivo" "$dc_b" >>"$DC_AFECTADOS" ;;
            esac
        done <"$DC_TMP/efectos.txt"
    done <"$DC_TMP/archivos.txt"

    if [ -n "$DC_TODOS" ]; then
        afectar_todos "$DC_TODOS"
    else
        for dc_servicio in $(listar_servicios); do
            if grep -q "^$dc_servicio	" "$DC_AFECTADOS"; then
                printf '%s|%s\n' "$dc_servicio" "$(razon_de "$dc_servicio")" >>"$P5_SALIDA/afectados.txt"
            fi
        done
    fi
    informar
}

# informar imprime la lista final de servicios afectados con su razón
informar() {
    if [ ! -s "$P5_SALIDA/afectados.txt" ]; then
        info "servicios afectados: ninguno; no se construye ni se despliega nada"
        return 0
    fi
    info "servicios afectados:"
    while IFS='|' read -r inf_servicio inf_razon; do
        info "  $inf_servicio: $inf_razon"
    done <"$P5_SALIDA/afectados.txt"
}

main "$@"
