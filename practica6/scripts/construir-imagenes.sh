#!/usr/bin/env bash
# Construye las imágenes ticketera/<servicio>:p6 en Docker.
# Uso: scripts/construir-imagenes.sh [pagos] [ordenes] [inventario]   (sin argumentos, las tres)
#
# Conviene correrlo con el clúster apagado (docker stop ticketera-p6-control-plane): compilar y Kafka compiten
# por la memoria.
#
# Órdenes e Inventario se construyen desde servicios/<nombre> si ya existe. Mientras no exista se usa la versión
# de una práctica anterior (practica3/producer y practica5/servicios/inventario), que funciona pero no emite
# trazas ni las métricas de esta práctica
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere docker
docker buildx version >/dev/null 2>&1 || falla "Falta el plugin buildx de Docker: los Dockerfile usan BuildKit" 2

[ $# -gt 0 ] || set -- pagos inventario ordenes
validar_servicios "$@"
for s in "$@"; do
    contexto=$P6_DIR archivo=$P6_DIR/servicios/$s/Dockerfile
    if [ ! -f "$archivo" ]; then
        case $s in
            ordenes) contexto=$P6_DIR/../practica3 archivo=$P6_DIR/../practica3/producer/Dockerfile ;;
            inventario) contexto=$P6_DIR/../practica5 archivo=$P6_DIR/../practica5/servicios/inventario/Dockerfile ;;
            *) falla "No existe $archivo" ;;
        esac
        echo "Aviso: servicios/$s todavía no existe; se usa la versión anterior, SIN trazas ni métricas nuevas" >&2
    fi
    docker build -f "$archivo" -t "ticketera/$s:p6" "$contexto"
done
