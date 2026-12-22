#!/bin/sh
set +x
set -eu
. "$(dirname "$0")/lib-comun.sh"

# preparar_imagen valida las variables y calcula el repositorio, el host y la ruta de la imagen del servicio
preparar_imagen() {
    exigir_variables TAG
    validar_tag "$TAG"
    cargar_servicio "$1"
    preparar_salida
    calcular_imagen
    estado_guardar "$SVC_NOMBRE" IMAGEN "$IMG_REPO"
    estado_guardar "$SVC_NOMBRE" TAG "$TAG"
}

# existe consulta al registro si el tag del commit ya está publicado y guarda su digest si es así
existe() {
    preparar_imagen "$1"
    estado=0
    digest=$(consultar_digest "$IMG_HOST" "$IMG_RUTA" "$TAG") || estado=$?
    case $estado in
        0)
            validar_digest "$digest"
            estado_guardar "$SVC_NOMBRE" REUTILIZADA si
            estado_guardar "$SVC_NOMBRE" DIGEST "$digest"
            estado_guardar "$SVC_NOMBRE" DIGEST_REGISTRO "$digest"
            info "$SVC_NOMBRE: el tag $TAG ya existe en el registro ($digest); no se reconstruye ni se republica"
            ;;
        3)
            estado_guardar "$SVC_NOMBRE" REUTILIZADA no
            info "$SVC_NOMBRE: el tag $TAG no existe en el registro; se construye"
            ;;
        *) fallar "no se pudo consultar el tag $TAG de $IMG_REPO en el registro" ;;
    esac
}

# escribir_credenciales crea el archivo de autenticación de Kaniko en una carpeta temporal que se borra al terminar
escribir_credenciales() {
    DOCKER_CONFIG=$(mktemp -d "$P5_SALIDA/.docker.XXXXXX")
    export DOCKER_CONFIG
    trap 'rm -rf "$DOCKER_CONFIG"' EXIT
    if [ -n "${REG_USUARIO:-}" ] && [ -n "${REG_TOKEN:-}" ]; then
        umask 077
        auth=$(printf '%s:%s' "$REG_USUARIO" "$REG_TOKEN" | base64 | tr -d '\n')
        printf '{"auths":{"%s":{"auth":"%s"}}}\n' "$IMG_HOST" "$auth" >"$DOCKER_CONFIG/config.json"
        unset auth
    fi
}

# construir construye la imagen con Kaniko y la publica con el tag del commit, guardando el digest exacto que se empujó
construir() {
    preparar_imagen "$1"
    if [ "$(estado_leer "$SVC_NOMBRE" REUTILIZADA)" = si ]; then
        info "$SVC_NOMBRE: se reutiliza la imagen ya publicada; Kaniko no corre"
        return 0
    fi
    [ -f "$P5_RAIZ/$SVC_DOCKERFILE" ] || fallar "no existe el Dockerfile $SVC_DOCKERFILE"
    [ -d "$P5_RAIZ/$SVC_CONTEXTO" ] || fallar "no existe el contexto de construcción $SVC_CONTEXTO"
    escribir_credenciales
    archivo_digest=$P5_SALIDA/digest-$SVC_NOMBRE.txt
    rm -f "$archivo_digest"
    set -- --context "dir://$P5_RAIZ/$SVC_CONTEXTO" --dockerfile "$P5_RAIZ/$SVC_DOCKERFILE" \
        --destination "$IMG_REPO:$TAG" --digest-file "$archivo_digest" --no-push-cache \
        --ignore-path=/product_uuid --ignore-path=/product_name
    if [ -n "${COMMIT:-}" ]; then
        set -- "$@" --label "org.opencontainers.image.revision=$COMMIT"
    fi
    if [ "${P5_REGISTRO_INSEGURO:-0}" = 1 ]; then
        set -- "$@" --insecure --skip-tls-verify
    fi
    inicio=$(ahora)
    info "$SVC_NOMBRE: Kaniko construye y publica $IMG_REPO:$TAG"
    "${P5_KANIKO:-/kaniko/executor}" "$@"
    [ -s "$archivo_digest" ] || fallar "Kaniko no escribió el digest de la imagen"
    digest=$(tr -d '[:space:]' <"$archivo_digest")
    validar_digest "$digest"
    chmod 0644 "$archivo_digest" 2>/dev/null || true
    estado_guardar "$SVC_NOMBRE" DIGEST_ARCHIVO "$digest"
    estado_guardar "$SVC_NOMBRE" DIGEST "$digest"
    estado_guardar "$SVC_NOMBRE" CONSTRUCCION_SEGUNDOS "$(($(ahora) - inicio))"
    info "$SVC_NOMBRE: imagen publicada, digest $digest"
}

# verificar comprueba que el tag publicado apunte al digest guardado y falla si no coinciden
verificar() {
    preparar_imagen "$1"
    esperado=$(estado_leer "$SVC_NOMBRE" DIGEST)
    [ -n "$esperado" ] || fallar "no hay digest guardado para $SVC_NOMBRE; falta construir o consultar la imagen"
    estado=0
    obtenido=$(consultar_digest "$IMG_HOST" "$IMG_RUTA" "$TAG") || estado=$?
    [ "$estado" -eq 0 ] || fallar "el tag $TAG de $IMG_REPO no se puede consultar después de publicarlo (código $estado)"
    if [ "$obtenido" != "$esperado" ]; then
        fallar "el tag $TAG apunta a $obtenido pero se construyó $esperado; no se continúa"
    fi
    estado_guardar "$SVC_NOMBRE" DIGEST_REGISTRO "$obtenido"
    info "$SVC_NOMBRE: el tag $TAG apunta al digest construido ($obtenido)"
}

# main atiende el subcomando recibido: existe, construir o verificar
main() {
    [ $# -eq 2 ] || fallar "uso: construir-imagen.sh existe|construir|verificar SERVICIO"
    case $1 in
        existe) existe "$2" ;;
        construir) construir "$2" ;;
        verificar) verificar "$2" ;;
        *) fallar "subcomando desconocido '$1'" ;;
    esac
}

main "$@"
