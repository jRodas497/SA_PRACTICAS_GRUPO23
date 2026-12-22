#!/bin/sh

P5_DIR_SCRIPTS=$(cd "$(dirname "$0")" && pwd)

# P5_RAIZ es la raíz del repositorio: la que informa git o, sin git, la que sale de la ubicación de los scripts
P5_RAIZ=${P5_RAIZ:-$(git rev-parse --show-toplevel 2>/dev/null || (cd "$P5_DIR_SCRIPTS/../../.." && pwd))}

# P5_MAPA es el archivo con la lista de servicios
P5_MAPA=${P5_MAPA:-$P5_RAIZ/practica5/ci/mapa-servicios.txt}

# P5_SALIDA es la carpeta de reportes y evidencia de la ejecución, que Jenkins archiva
P5_SALIDA=${P5_SALIDA:-$P5_RAIZ/practica5/ci/salida}

# P5_CACHE es la carpeta de cachés de dependencias y de la base de Trivy, que no se archiva
P5_CACHE=${P5_CACHE:-$P5_RAIZ/practica5/ci/cache}

# info imprime un mensaje de avance
info() {
    printf '%s\n' "$*"
}

# aviso imprime una advertencia que no detiene el pipeline
aviso() {
    printf 'ADVERTENCIA: %s\n' "$*" >&2
}

# fallar imprime el motivo y termina con error
fallar() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

# exigir_variables termina con error si alguna variable de entorno recibida está vacía
exigir_variables() {
    for exv_nombre in "$@"; do
        eval "exv_valor=\${$exv_nombre:-}"
        [ -n "$exv_valor" ] || fallar "falta la variable $exv_nombre"
    done
}

# preparar_salida crea las carpetas de la ejecución con permisos para todos los contenedores del pod
preparar_salida() {
    mkdir -p "$P5_SALIDA/estado" "$P5_SALIDA/junit" "$P5_CACHE"
    chmod 0777 "$P5_SALIDA" "$P5_SALIDA/estado" "$P5_SALIDA/junit" "$P5_CACHE" 2>/dev/null || true
}

# ahora imprime la hora actual en segundos desde 1970
ahora() {
    date +%s
}

# listar_servicios imprime el nombre de cada servicio del mapa, uno por línea
listar_servicios() {
    [ -f "$P5_MAPA" ] || fallar "no existe el mapa de servicios $P5_MAPA"
    awk -F'|' '!/^[[:space:]]*#/ && NF >= 16 {print $1}' "$P5_MAPA"
}

# cargar_servicio lee del mapa la línea del servicio recibido y deja sus campos en variables SVC_*
cargar_servicio() {
    cs_linea=$(awk -F'|' -v n="$1" '!/^[[:space:]]*#/ && $1 == n && NF >= 16 {print; exit}' "$P5_MAPA")
    [ -n "$cs_linea" ] || fallar "el servicio '$1' no está en $P5_MAPA"
    SVC_NOMBRE=$(printf '%s\n' "$cs_linea" | cut -d'|' -f1)
    SVC_LENGUAJE=$(printf '%s\n' "$cs_linea" | cut -d'|' -f2)
    SVC_FUENTES=$(printf '%s\n' "$cs_linea" | cut -d'|' -f3)
    SVC_COMPARTIDAS=$(printf '%s\n' "$cs_linea" | cut -d'|' -f4)
    SVC_CONTENEDOR=$(printf '%s\n' "$cs_linea" | cut -d'|' -f5)
    SVC_BUILD=$(printf '%s\n' "$cs_linea" | cut -d'|' -f6)
    SVC_UNITARIAS=$(printf '%s\n' "$cs_linea" | cut -d'|' -f7)
    SVC_INTEGRACION=$(printf '%s\n' "$cs_linea" | cut -d'|' -f8)
    SVC_JUNIT=$(printf '%s\n' "$cs_linea" | cut -d'|' -f9)
    SVC_DOCKERFILE=$(printf '%s\n' "$cs_linea" | cut -d'|' -f10)
    SVC_CONTEXTO=$(printf '%s\n' "$cs_linea" | cut -d'|' -f11)
    SVC_CHART=$(printf '%s\n' "$cs_linea" | cut -d'|' -f12)
    SVC_VALUES=$(printf '%s\n' "$cs_linea" | cut -d'|' -f13)
    SVC_RELEASE=$(printf '%s\n' "$cs_linea" | cut -d'|' -f14)
    SVC_PUERTO=$(printf '%s\n' "$cs_linea" | cut -d'|' -f15)
    SVC_HEALTH=$(printf '%s\n' "$cs_linea" | cut -d'|' -f16)
    export SVC_NOMBRE SVC_LENGUAJE SVC_FUENTES SVC_COMPARTIDAS SVC_CONTENEDOR SVC_BUILD SVC_UNITARIAS SVC_INTEGRACION
    export SVC_JUNIT SVC_DOCKERFILE SVC_CONTEXTO SVC_CHART SVC_VALUES SVC_RELEASE SVC_PUERTO SVC_HEALTH
}

# estado_guardar escribe CLAVE=valor en el archivo de estado del servicio, reemplazando el valor anterior
estado_guardar() {
    eg_archivo=$P5_SALIDA/estado/$1.env
    mkdir -p "$P5_SALIDA/estado"
    eg_nuevo=$(mktemp "$P5_SALIDA/estado/.nuevo.XXXXXX")
    if [ -f "$eg_archivo" ]; then
        grep -v "^$2=" "$eg_archivo" >"$eg_nuevo" || true
    fi
    printf '%s=%s\n' "$2" "$3" >>"$eg_nuevo"
    chmod 0644 "$eg_nuevo"
    mv "$eg_nuevo" "$eg_archivo"
}

# estado_leer imprime el valor guardado de una clave del servicio, o nada si no existe
estado_leer() {
    el_archivo=$P5_SALIDA/estado/$1.env
    [ -f "$el_archivo" ] || return 0
    sed -n "s/^$2=//p" "$el_archivo" | tail -n 1
}

# json_escapar imprime el texto recibido con comillas, barras y saltos de línea escapados para JSON
json_escapar() {
    printf '%s' "$1" | awk 'BEGIN { ORS = "" } { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, ""); if (NR > 1) print "\\n"; print }'
}

# validar_tag termina con error si el tag no son 7 caracteres hexadecimales o es latest
validar_tag() {
    case $1 in
        latest) fallar "el tag no puede ser latest" ;;
    esac
    printf '%s' "$1" | grep -Eq '^[0-9a-f]{7}$' || fallar "el tag '$1' no es el hash corto de 7 caracteres del commit"
}

# validar_digest termina con error si el valor no tiene la forma sha256 con 64 hexadecimales
validar_digest() {
    printf '%s' "$1" | grep -Eq '^sha256:[0-9a-f]{64}$' || fallar "el digest '$1' no tiene la forma sha256:<64 hexadecimales>"
}

# registro_esquema imprime http para el registro de prueba sin TLS y https para cualquier otro
registro_esquema() {
    if [ "${P5_REGISTRO_INSEGURO:-0}" = 1 ]; then
        printf 'http'
    else
        printf 'https'
    fi
}

# curl_registro hace una petición HEAD o GET al registro con la configuración por entrada estándar, sin credenciales en los argumentos
curl_registro() {
    cr_metodo=$1
    cr_url=$2
    cr_cabeceras=$3
    cr_salida=$4
    cr_extra=${5:-}
    {
        printf 'silent\nmax-time = 30\nconnect-timeout = 10\n'
        printf 'url = "%s"\n' "$cr_url"
        printf 'dump-header = "%s"\n' "$cr_cabeceras"
        printf 'output = "%s"\n' "$cr_salida"
        printf 'write-out = "%%{http_code}"\n'
        [ "$cr_metodo" = HEAD ] && printf 'head\n'
        printf 'header = "Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json"\n'
        [ -n "$cr_extra" ] && printf '%s\n' "$cr_extra"
        true
    } | curl --config -
}

# desafio_campo extrae un campo del encabezado WWW-Authenticate, por ejemplo realm, service o scope
desafio_campo() {
    grep -i '^www-authenticate:' "$1" | tr -d '\r' | sed -n "s/.*[ ,]$2=\"\([^\"]*\)\".*/\1/p" | head -n 1
}

# consultar_digest imprime el digest al que apunta un tag; sale con 3 si el tag no existe y con 1 ante cualquier otro error
consultar_digest() {
    cd_host=$1
    cd_repo=$2
    cd_tag=$3
    cd_url="$(registro_esquema)://$cd_host/v2/$cd_repo/manifests/$cd_tag"
    cd_tmp=$(mktemp -d)
    cd_estado=$(curl_registro HEAD "$cd_url" "$cd_tmp/cabeceras" /dev/null) || { rm -rf "$cd_tmp"; return 1; }
    if [ "$cd_estado" = 401 ]; then
        cd_realm=$(desafio_campo "$cd_tmp/cabeceras" realm)
        if grep -qi '^www-authenticate: *bearer' "$cd_tmp/cabeceras" && [ -n "$cd_realm" ]; then
            cd_servicio=$(desafio_campo "$cd_tmp/cabeceras" service)
            cd_alcance=$(desafio_campo "$cd_tmp/cabeceras" scope)
            [ -n "$cd_alcance" ] || cd_alcance="repository:$cd_repo:pull"
            cd_credencial=
            [ -n "${REG_USUARIO:-}" ] && cd_credencial="user = \"$REG_USUARIO:$REG_TOKEN\""
            cd_estado=$(curl_registro GET "$cd_realm?service=$cd_servicio&scope=$cd_alcance" "$cd_tmp/cabeceras-token" "$cd_tmp/token.json" "$cd_credencial") || { rm -rf "$cd_tmp"; return 1; }
            [ "$cd_estado" = 200 ] || { printf 'el registro rechazó las credenciales al pedir el token (HTTP %s)\n' "$cd_estado" >&2; rm -rf "$cd_tmp"; return 1; }
            cd_token=$(tr -d '\n' <"$cd_tmp/token.json" | sed -n 's/.*"\(access_\)\{0,1\}token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\2/p')
            [ -n "$cd_token" ] || { printf 'la respuesta del registro no trae token\n' >&2; rm -rf "$cd_tmp"; return 1; }
            cd_estado=$(curl_registro HEAD "$cd_url" "$cd_tmp/cabeceras" /dev/null "header = \"Authorization: Bearer $cd_token\"") || { rm -rf "$cd_tmp"; return 1; }
        elif grep -qi '^www-authenticate: *basic' "$cd_tmp/cabeceras" && [ -n "${REG_USUARIO:-}" ]; then
            cd_estado=$(curl_registro HEAD "$cd_url" "$cd_tmp/cabeceras" /dev/null "user = \"$REG_USUARIO:$REG_TOKEN\"") || { rm -rf "$cd_tmp"; return 1; }
        fi
    fi
    case $cd_estado in
        200)
            cd_digest=$(grep -i '^docker-content-digest:' "$cd_tmp/cabeceras" | tr -d '\r' | sed 's/^[^:]*:[[:space:]]*//' | tail -n 1)
            rm -rf "$cd_tmp"
            [ -n "$cd_digest" ] || { printf 'el registro respondió 200 sin Docker-Content-Digest\n' >&2; return 1; }
            printf '%s\n' "$cd_digest"
            ;;
        404)
            rm -rf "$cd_tmp"
            return 3
            ;;
        *)
            printf 'el registro respondió HTTP %s al consultar %s:%s\n' "$cd_estado" "$cd_repo" "$cd_tag" >&2
            rm -rf "$cd_tmp"
            return 1
            ;;
    esac
}

# calcular_imagen deja en IMG_HOST, IMG_RUTA e IMG_REPO el host, la ruta y el repositorio de la imagen del servicio cargado
calcular_imagen() {
    exigir_variables REGISTRO
    IMG_HOST=${REGISTRO%%/*}
    case $REGISTRO in
        */*) IMG_RUTA=${REGISTRO#*/}/ticketera-$SVC_NOMBRE ;;
        *) IMG_RUTA=ticketera-$SVC_NOMBRE ;;
    esac
    IMG_REPO=$REGISTRO/ticketera-$SVC_NOMBRE
    export IMG_HOST IMG_RUTA IMG_REPO
}

# historial_tsv convierte el JSON de helm history recibido por la entrada estándar en líneas revisión, estado y descripción separadas por tabulador
historial_tsv() {
    awk '
    function emitir() {
        if (rev != "") printf "%s\t%s\t%s\n", rev, estado, desc
        rev = ""; estado = ""; desc = ""
    }
    function asignar(clave, valor) {
        if (clave == "revision") rev = valor
        else if (clave == "status") estado = valor
        else if (clave == "description") desc = valor
    }
    BEGIN { RS = "\001"; modo = 0; profundidad = 0 }
    {
        n = length($0)
        i = 1
        while (i <= n) {
            c = substr($0, i, 1)
            if (c == "{") { profundidad++; modo = 0; rev = ""; estado = ""; desc = ""; i++ }
            else if (c == "}") { if (modo == 3) asignar(clave, literal); emitir(); profundidad--; modo = 0; i++ }
            else if (c == ",") { if (modo == 3) asignar(clave, literal); modo = 0; i++ }
            else if (c == ":") { modo = 2; i++ }
            else if (c == "\"") {
                valor = ""
                i++
                while (i <= n) {
                    d = substr($0, i, 1)
                    if (d == "\\") { valor = valor substr($0, i + 1, 1); i += 2; continue }
                    if (d == "\"") break
                    valor = valor d
                    i++
                }
                i++
                if (modo == 0) { clave = valor; modo = 1 }
                else if (modo == 2) { asignar(clave, valor); modo = 4 }
            }
            else if (c ~ /[ \t\r\n\[\]]/) { i++ }
            else {
                literal = ""
                while (i <= n && substr($0, i, 1) !~ /[,}\] \t\r\n]/) { literal = literal substr($0, i, 1); i++ }
                if (modo == 2) { asignar(clave, literal); modo = 4 }
            }
        }
    }'
}

# revision_sana imprime la revisión más alta en estado deployed de un historial en formato revisión, estado y descripción
revision_sana() {
    awk -F'\t' '$2 == "deployed" && ($1 + 0) > mayor { mayor = $1 + 0 } END { if (mayor > 0) print mayor }'
}

# leer_historial imprime el historial del release cargado como líneas revisión, estado y descripción; no imprime nada si el release no existe
leer_historial() {
    lh_errores=$(mktemp)
    lh_codigo=0
    lh_crudo=$(helm history "$SVC_RELEASE" -n "$1" --max 50 -o json 2>"$lh_errores") || lh_codigo=$?
    if [ "$lh_codigo" -ne 0 ]; then
        if grep -qi 'not found' "$lh_errores"; then
            rm -f "$lh_errores"
            return 0
        fi
        cat "$lh_errores" >&2
        rm -f "$lh_errores"
        fallar "no se pudo leer el historial de $SVC_RELEASE en $1"
    fi
    rm -f "$lh_errores"
    printf '%s' "$lh_crudo" | historial_tsv
}
