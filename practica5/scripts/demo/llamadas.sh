#!/bin/sh
# Llama al health check de un servicio cada PAUSA segundos durante SEGUNDOS y escribe una línea por llamada:
# hora UTC, OK o FALLA, y el detalle si falló. Corre dentro del pod que crea trafico.sh.
# Cada llamada abre una conexión nueva, así que pasa por el Service y puede caer en cualquier réplica.
# Uso: llamadas.sh DIRECCION SERVICIO_DE_SALUD SEGUNDOS [PAUSA]     (el contrato va en la variable HEALTH_PROTO)
set -eu
direccion=$1
salud=$2
segundos=$3
pausa=${4:-0.2}
carpeta=$(mktemp -d)
printf '%s\n' "$HEALTH_PROTO" >"$carpeta/health.proto"
fin=$(($(date +%s) + segundos))
while [ "$(date +%s)" -lt "$fin" ]; do
    respuesta=$(grpcurl -plaintext -connect-timeout 2 -max-time 3 -import-path "$carpeta" -proto health.proto \
        -d "{\"service\":\"$salud\"}" "$direccion" grpc.health.v1.Health/Check 2>&1) || true
    hora=$(date -u +%H:%M:%S)
    case $respuesta in
        *'"SERVING"'*) echo "$hora OK" ;;
        *) echo "$hora FALLA $(printf '%s' "$respuesta" | tr -s '\n\t ' ' ')" ;;
    esac
    sleep "$pausa"
done
