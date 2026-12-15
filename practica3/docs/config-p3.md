# Configuración común de la Práctica 3

Nombres, puertos, imágenes y variables que usan los manifiestos, los servicios y los scripts del flujo de eventos de órdenes sobre Kafka (Strimzi), Apicurio Registry y Redis.

## Índice

1. [Introducción](#1-introducción)
2. [Clúster y contexto](#2-clúster-y-contexto)
3. [Recursos y nombres](#3-recursos-y-nombres)
4. [Variables de entorno](#4-variables-de-entorno)
5. [Acceso desde la máquina](#5-acceso-desde-la-máquina)
6. [Versiones](#6-versiones)
7. [Schema Registry: API y formato de los mensajes](#7-schema-registry-api-y-formato-de-los-mensajes)
8. [Crear y verificar el clúster](#8-crear-y-verificar-el-clúster)
9. [Conclusiones](#9-conclusiones)

## 1. Introducción

El sistema publica un evento `OrdenCreada` en Kafka cuando llega una llamada gRPC `CrearOrden`, y un consumidor de pagos lo procesa una sola vez usando Redis. Todo corre en un clúster local de kind, dentro de un único namespace, y Kafka se instala solo con el operador Strimzi.

Este documento es la referencia de nombres. Los manifiestos, los servicios y los scripts usan exactamente lo que aparece aquí, para que ninguno tenga que adivinar una dirección, un puerto o el nombre de una variable.

## 2. Clúster y contexto

| Elemento | Valor |
|---|---|
| Clúster de kind | `ticketera-p3` |
| Contexto de kubectl | `kind-ticketera-p3` |
| Contenedor del nodo | `ticketera-p3-control-plane` |
| Namespace de la práctica | `ticketera-p3` |
| Configuración del clúster | `infra/kind.yaml` |

Reglas de uso:

- Todo comando de `kubectl` lleva `--context kind-ticketera-p3` y `-n ticketera-p3`, para no depender del contexto actual.
- Los scripts reciben `KUBE_CONTEXT` y `NAMESPACE` (por defecto `ticketera-p3`) como variables. Si `KUBE_CONTEXT` no está definida, `scripts/publish-duplicates.sh` usa el contexto actual y solo acepta contextos `kind-*`. Por eso conviene exportarla antes de correrlo:

```bash
export KUBE_CONTEXT=kind-ticketera-p3
```

- kind agrega el contexto nuevo al kubeconfig activo y lo deja como contexto actual. Para no tocar los contextos de otros clústeres se usa un kubeconfig aparte, solo en la terminal donde se trabaja con esta práctica:

```bash
export KUBECONFIG="$HOME/.kube/ticketera-p3.yaml"
```

## 3. Recursos y nombres

Todo vive en el namespace `ticketera-p3`.

| Recurso | Tipo | Nombre | Puerto | Dirección dentro del clúster |
|---|---|---|---|---|
| Clúster de Kafka | `Kafka` | `ticketera` | 9092 | `ticketera-kafka-bootstrap:9092` |
| Nodos de Kafka | `KafkaNodePool` | `mixto` (controller y broker, 1 réplica) | | |
| Tópico de órdenes | `KafkaTopic` | `ordenes.creadas` (3 particiones) | | |
| Tópico de pagos | `KafkaTopic` | `pagos.procesados` (3 particiones) | | |
| Tópico de errores | `KafkaTopic` | `ordenes.dlq` (1 partición) | | |
| Schema Registry | Service | `apicurio-registry` | 8080 | `apicurio-registry:8080` |
| Redis | Service | `redis` | 6379 | `redis:6379` |
| Productor de órdenes | Service y Deployment | `productor-ordenes` | 50051 (gRPC) | `productor-ordenes:50051` |
| Consumidor de pagos | Deployment | `consumidor-pagos` | 8081 (salud, HTTP) | |
| Configuración de las aplicaciones | ConfigMap | `configuracion-aplicaciones` | | |

Los manifiestos de la infraestructura son `infra/namespace.yaml`, `infra/strimzi/strimzi-cluster-operator-1.3.1.yaml` (se aplica siempre con `-n ticketera-p3`), `infra/kafka/kafka.yaml`, `infra/kafka/topics.yaml`, `infra/apicurio/apicurio-registry.yaml`, `infra/redis/redis.yaml` e `infra/apps/pagos-ledger-pvc.yaml`.

Los manifiestos de las aplicaciones son `infra/apps/configuracion.yaml`, `infra/apps/productor-ordenes.yaml` y `infra/apps/consumidor-pagos.yaml`. El script `infra/install.sh` aplica los de la infraestructura y los de las aplicaciones en orden (sección 8).

Sondas de las aplicaciones:

- Productor: sonda gRPC de salud (`grpc.health.v1.Health`) en el puerto 50051. La `startupProbe` da hasta 3 minutos para el arranque, y después actúan `readinessProbe` y `livenessProbe`.
- Consumidor: sondas HTTP en el puerto 8081. La `startupProbe`, la `readinessProbe` y la `livenessProbe` consultan `GET /healthz`, que responde 200 cuando el consumidor terminó de arrancar y 503 antes.

El Service de Kafka se llama `ticketera-kafka-bootstrap` y el pod del broker, `ticketera-mixto-0`. Apicurio guarda los esquemas en Kafka (almacenamiento `kafkasql`) y crea por su cuenta los tópicos `kafkasql-journal`, `kafkasql-snapshots` y `registry-events`, que se suman a los tres de la práctica.

Los tópicos tienen factor de replicación 1 porque hay un solo broker. Un solo broker no da alta disponibilidad ni garantiza no perder datos si el nodo se pierde.

Volúmenes:

| Volumen | Nombre del PVC | Montaje | Uso |
|---|---|---|---|
| Datos de Redis | `redis-data` | `/data` | Persistencia de Redis |
| Registro de cobros | `pagos-ledger` | `/data` | Archivo `ledger.db` del consumidor |

El consumidor corre con una sola réplica y con estrategia `Recreate`. El registro de cobros es un archivo en un volumen de un solo escritor, así que nunca debe haber dos pods del consumidor a la vez.

Imágenes de las aplicaciones. Todas llevan una etiqueta explícita distinta de `latest` y se cargan al clúster con kind (sección 8), por eso los Deployments usan `imagePullPolicy: IfNotPresent`.

| Imagen | Contenido |
|---|---|
| `ticketera/productor-ordenes:dev` | Productor de órdenes (gRPC `CrearOrden`). La misma imagen sirve para la herramienta de duplicados, que usa otra clase principal |
| `ticketera/consumidor-pagos:dev` | Consumidor de pagos |

El script `scripts/publish-duplicates.sh` crea un Job con nombre `publicar-duplicados-<fecha-hora>` que usa la imagen del productor. Por defecto, la herramienta publica el mismo evento 100 veces.

Imágenes de la infraestructura. También hay que cargar al nodo `quay.io/strimzi/operator:1.3.1`, `quay.io/strimzi/kafka:1.3.1-kafka-4.3.2`, `quay.io/apicurio/apicurio-registry:3.3.6` y `redis:8.12.2-alpine`. Una vez descargadas con `docker pull`, se cargan con el mismo método de la sección 8.

Etiquetas de los recursos de las aplicaciones:

- `app.kubernetes.io/name`: el nombre del recurso (por ejemplo `consumidor-pagos`).
- `app.kubernetes.io/part-of`: `ticketera-p3`.

Con eso un pod se selecciona así: `-l app.kubernetes.io/name=consumidor-pagos`.

## 4. Variables de entorno

Variables que reciben las aplicaciones. Salen del ConfigMap `configuracion-aplicaciones`, excepto `ORDEN_ESQUEMA_VERSION`, que está en el `env` del Deployment `productor-ordenes` para cambiarla con `kubectl set env` sin tocar el ConfigMap. Un cambio en el ConfigMap llega a un pod cuando este se vuelve a crear.

| Variable | Valor | La usan |
|---|---|---|
| `KAFKA_BOOTSTRAP_SERVERS` | `ticketera-kafka-bootstrap:9092` | Productor, consumidor, herramienta de duplicados |
| `SCHEMA_REGISTRY_URL` | `http://apicurio-registry:8080/apis/ccompat/v7` | Productor, consumidor, herramienta de duplicados |
| `REDIS_ADDR` | `redis:6379` | Consumidor |
| `PAYMENT_LEDGER_PATH` | `/data/ledger.db` | Consumidor |
| `KAFKA_GROUP_ID` | `pagos` | Consumidor |
| `TOPICO_ORDENES_CREADAS` | `ordenes.creadas` | Productor, consumidor, herramienta de duplicados |
| `TOPICO_PAGOS_PROCESADOS` | `pagos.procesados` | Consumidor |
| `TOPICO_ORDENES_DLQ` | `ordenes.dlq` | Consumidor |
| `GRPC_PORT` | `50051` | Productor |
| `ORDEN_ESQUEMA_VERSION` | `1` por defecto; `2` escribe `OrdenCreada` v2 | Productor, herramienta de duplicados |
| `ESPERA_CONFIRMACION` | `10s` por defecto; espera máxima de la confirmación de Kafka | Productor, herramienta de duplicados |
| `HEALTH_PORT` | `8081` | Consumidor |

El consumidor también recibe `GRPC_PORT` y `ESPERA_CONFIRMACION` por `envFrom`, porque el ConfigMap es compartido, y no las usa.

Variables de los scripts, con los valores por defecto de `scripts/publish-duplicates.sh`:

| Variable | Valor por defecto |
|---|---|
| `KUBE_CONTEXT` | El contexto actual de kubectl; solo se aceptan contextos `kind-*` |
| `NAMESPACE` | `ticketera-p3` |
| `IMAGEN_PRODUCTOR` | `ticketera/productor-ordenes:dev` |
| `LIMITE_SEGUNDOS` | `300` (tiempo máximo del Job) |

El script también acepta `KAFKA_BOOTSTRAP_SERVERS`, `SCHEMA_REGISTRY_URL`, `TOPICO_ORDENES_CREADAS` y `ORDEN_ESQUEMA_VERSION`, con los valores de la primera tabla, y los pasa al Job. No pasa `ESPERA_CONFIRMACION`, así que dentro del Job vale `10s`.

Variables de `infra/install.sh`:

| Variable | Valor por defecto |
|---|---|
| `NOMBRE_CLUSTER` | `ticketera-p3` |
| `KUBE_CONTEXT` | `kind-ticketera-p3`; debe ser `kind-<NOMBRE_CLUSTER>` |
| `NAMESPACE` | `ticketera-p3`; es el único valor posible porque los manifiestos lo fijan |
| `IMAGEN_PRODUCTOR` | `ticketera/productor-ordenes:dev` |
| `IMAGEN_CONSUMIDOR` | `ticketera/consumidor-pagos:dev` |
| `PLATAFORMA` | `linux/amd64`, para cargar una imagen como archivo |
| `LIMITE_PASO_SEGUNDOS` | `900` (espera máxima de cada operación) |

Ninguna variable lleva secretos. Redis no usa contraseña y solo se alcanza desde dentro del clúster o por `port-forward`.

## 5. Acceso desde la máquina

Los servicios no se publican en puertos del equipo. Para probarlos desde la terminal se usa `port-forward`, con puertos locales poco comunes:

| Servicio | Puerto local | Comando |
|---|---|---|
| Productor (gRPC) | 25051 | `kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/productor-ordenes 25051:50051` |
| Schema Registry | 28080 | `kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/apicurio-registry 28080:8080` |
| Redis | 26379 | `kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/redis 26379:6379` |

Cada comando se queda corriendo en su terminal. Estos servicios existen cuando termina la instalación completa.

## 6. Versiones

Ninguna imagen usa `latest` y todas las versiones de la tabla están fijadas.

| Componente | Versión | Estado | Dónde se fija |
|---|---|---|---|
| kind | v0.33.0 | Fijada | Herramienta local |
| Imagen del nodo | `kindest/node:v1.36.4` con digest | Fijada | `infra/kind.yaml` |
| kubectl | Dentro de una versión menor de la del clúster (1.36) | Fijada | Herramienta local |
| Strimzi | 1.3.1 | Fijada | `infra/strimzi/strimzi-cluster-operator-1.3.1.yaml` |
| Operador de Strimzi | `quay.io/strimzi/operator:1.3.1` | Fijada | `infra/strimzi/strimzi-cluster-operator-1.3.1.yaml` |
| Kafka | 4.3.2 | Fijada | `infra/kafka/kafka.yaml` |
| Imagen de Kafka | `quay.io/strimzi/kafka:1.3.1-kafka-4.3.2` | Fijada | `infra/strimzi/strimzi-cluster-operator-1.3.1.yaml`, según la versión de `infra/kafka/kafka.yaml` |
| Apicurio Registry | 3.3.6 | Fijada | `infra/apicurio/apicurio-registry.yaml` |
| Redis | `redis:8.12.2-alpine` | Fijada | `infra/redis/redis.yaml` |

Strimzi 1.3.1 está probado con Kubernetes 1.32 a 1.37 y soporta las versiones de Kafka 4.2.x y 4.3.x. Por eso el nodo de Kubernetes es el 1.36.4, que queda dentro del rango probado y no en su borde, en lugar del 1.37.0, la imagen por defecto y la más nueva de kind v0.33.0.

## 7. Schema Registry: API y formato de los mensajes

Apicurio Registry expone dos APIs:

| API | Ruta |
|---|---|
| API propia, versión 3 | `/apis/registry/v3` |
| Compatible con Confluent, versión 7 | `/apis/ccompat/v7` |

Las aplicaciones usan la API compatible con Confluent (`SCHEMA_REGISTRY_URL`), así que los mensajes llevan el formato de Confluent:

| Bytes | Contenido |
|---|---|
| 0 | Byte mágico, siempre `0` |
| 1 a 4 | ID del esquema, entero de 4 bytes en big-endian |
| 5 en adelante | Evento en Avro binario |

Reglas:

- El nombre de cada subject es el del tópico con el sufijo `-value`: `ordenes.creadas-value`, `pagos.procesados-value` y `ordenes.dlq-value`.
- Los esquemas se registran en el grupo `default`. La API compatible con Confluent no ve los artefactos que están en otro grupo.
- La regla de compatibilidad `BACKWARD` es global, así cubre los tres subjects. Se declara con la variable `APICURIO_RULES_GLOBAL_COMPATIBILITY=BACKWARD` en el Deployment, no con una llamada aparte, y se consulta con `GET /apis/registry/v3/admin/rules/COMPATIBILITY`.
- Registrar un esquema incompatible por `/apis/ccompat/v7` responde HTTP 409 con el mensaje `Incompatible artifact ... [AVRO]`.
- El borrado de subjects está habilitado en la 3.3.6.
- Los archivos `.avsc` de la carpeta `schemas/` son la única fuente de los esquemas.

## 8. Crear y verificar el clúster

La instalación completa se hace con un solo comando, desde la carpeta `practica3/`:

```bash
export KUBECONFIG="$HOME/.kube/ticketera-p3.yaml"
infra/install.sh
```

El script crea el clúster si no existe, carga las imágenes que falten en el nodo, aplica los manifiestos, registra la versión 1 de los tres esquemas y se puede repetir. Al repetirlo, `ORDEN_ESQUEMA_VERSION` vuelve a `1`. El consumidor se omite mientras no existan su imagen ni `consumer/Dockerfile`.

La primera vez se necesita internet: se descargan las imágenes de la infraestructura y el build del productor descarga sus imágenes base y sus dependencias.

Una imagen de aplicación que ya está en el nodo no se vuelve a cargar. Después de reconstruirla con la misma etiqueta hay que cargarla a mano, como se indica más abajo, y reiniciar su Deployment con `kubectl rollout restart`.

Para crear y revisar solo el clúster, desde la misma carpeta:

```bash
export KUBECONFIG="$HOME/.kube/ticketera-p3.yaml"
kind create cluster --config infra/kind.yaml --wait 120s
kubectl --context kind-ticketera-p3 get nodes -o wide
kubectl --context kind-ticketera-p3 wait --for=condition=Ready node --all --timeout=120s
kubectl --context kind-ticketera-p3 -n kube-system get pods
kubectl --context kind-ticketera-p3 get storageclass
```

Resultado esperado: el nodo `ticketera-p3-control-plane` en `Ready`, los pods de `kube-system` en `Running` y una StorageClass marcada como `(default)`.

Con el almacén de imágenes de containerd de Docker, `kind load docker-image` puede fallar con `ctr: content digest sha256:... not found`, porque la imagen es multiplataforma y Docker solo guarda los datos de la plataforma local. Guardar solo `linux/amd64` y cargar el archivo evita el error. En una máquina arm64 se usa `linux/arm64`.

Para cargar una imagen y comprobar que quedó dentro del nodo:

```bash
IMAGEN=ticketera/consumidor-pagos:dev
mkdir -p "$HOME/.cache/kind-imagenes"
docker save --platform linux/amd64 "$IMAGEN" -o "$HOME/.cache/kind-imagenes/imagen.tar"
kind load image-archive "$HOME/.cache/kind-imagenes/imagen.tar" --name ticketera-p3
rm "$HOME/.cache/kind-imagenes/imagen.tar"
docker exec ticketera-p3-control-plane crictl images
```

`crictl images` muestra el nombre completo de la imagen, con su registro y su etiqueta: `docker.io/<nombre>` para las imágenes de Docker Hub y de las aplicaciones, y `quay.io/<nombre>` para las de quay.io. Ese es el nombre que usan los Deployments con `imagePullPolicy: IfNotPresent`. En los manifiestos, una imagen de Docker Hub puede escribirse sin el prefijo `docker.io/`, pero las de quay.io se escriben completas.

Para borrar el clúster y empezar de cero:

```bash
kind delete cluster --name ticketera-p3
```

Borrar el clúster elimina también los volúmenes: kind guarda los PVC dentro del contenedor del nodo.

## 9. Conclusiones

Con un clúster de kind de un solo nodo, un namespace único y nombres fijos para recursos, imágenes y variables, cada pieza del sistema puede escribirse y probarse por separado sin acordar direcciones a mano. La instalación completa vuelve a crear todo desde cero con los mismos nombres. La infraestructura se desplegó y verificó en el clúster: el broker, el Registry y Redis recuperan su estado después de borrar sus pods.
