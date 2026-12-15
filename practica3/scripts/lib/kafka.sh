# Lectura de mensajes desde el pod del broker, con las herramientas de Kafka que trae la imagen de Strimzi.
# Necesita comun.sh. Los valores por defecto son los de docs/config-p3.md.

KAFKA_CLUSTER="${KAFKA_CLUSTER:-ticketera}"
KAFKA_BOOTSTRAP_SERVERS="${KAFKA_BOOTSTRAP_SERVERS:-ticketera-kafka-bootstrap:9092}"

# buscar_broker: deja en `broker` el nombre de un pod con rol de broker; Strimzi etiqueta esos pods con
# strimzi.io/cluster=<recurso Kafka> y strimzi.io/broker-role=true
buscar_broker() {
  broker="$(k get pods -l "strimzi.io/cluster=$KAFKA_CLUSTER,strimzi.io/broker-role=true" \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  [[ -n "$broker" ]] || falla "No hay pod de broker del clúster Kafka $KAFKA_CLUSTER en $NAMESPACE"
}

# consola ARGS...: corre kafka-console-consumer en el broker; los mensajes salen por stdout tal cual, en
# binario. Su stderr ("Processed a total of N messages") va a CONSOLA_LOG
consola() {
  k exec "$broker" -c kafka -- /opt/kafka/bin/kafka-console-consumer.sh \
    --bootstrap-server "$KAFKA_BOOTSTRAP_SERVERS" "$@" 2>>"${CONSOLA_LOG:-/dev/null}"
}

# id_escritor ARCHIVO: lee la cabecera del formato Confluent (byte 0 = 0; bytes 1 a 4 = id del esquema
# escritor, en big-endian) e imprime el id. Devuelve 1 si el archivo no empieza con esa cabecera
id_escritor() {
  local b
  read -r -a b <<<"$(od -An -tu1 -N5 "$1" 2>/dev/null)"
  ((${#b[@]} == 5 && b[0] == 0)) || return 1
  echo $((b[1] << 24 | b[2] << 16 | b[3] << 8 | b[4]))
}
