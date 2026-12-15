# Runbook de la Práctica 3

Cómo instalar el sistema de eventos de órdenes, comprobar que quedó bien y recuperarlo cuando algo falla.

## Índice

1. [Introducción](#1-introducción)
2. [Desarrollo](#2-desarrollo)
   - [2.1 Requisitos](#21-requisitos)
   - [2.2 Instalación](#22-instalación)
   - [2.3 Empezar de cero](#23-empezar-de-cero)
   - [2.4 Verificación](#24-verificación)
   - [2.5 Acceso desde la máquina](#25-acceso-desde-la-máquina)
   - [2.6 Fallas y recuperación](#26-fallas-y-recuperación)
   - [2.7 Si algo no arranca](#27-si-algo-no-arranca)
3. [Conclusiones](#3-conclusiones)

## 1. Introducción

El productor de órdenes recibe `CrearOrden` por gRPC y publica `OrdenCreada` en Kafka. El consumidor de pagos lee esa orden, usa Redis y su registro de cobros para no cobrar dos veces, y publica `PagoProcesado`. Los esquemas Avro están en Apicurio Registry. Todo corre en el namespace `ticketera-p3` de un clúster local de kind.

El recorrido completo está en [diagrama-eventos.drawio](diagrama-eventos.drawio) y los nombres, puertos y variables, en [config-p3.md](config-p3.md).

![Diagrama del flujo de eventos de órdenes](diagrama-eventos.jpg)

El segundo diagrama muestra cómo el consumidor procesa cada orden una sola vez: reserva la clave en Redis, revisa el registro de cobros, cobra, publica `PagoProcesado` y solo al final confirma el offset. La fuente editable está en [secuencia-consumidor.drawio](diagramas/secuencia-consumidor.drawio). El detalle de cada paso y de la recuperación ante caídas está en [consumidor-idempotente.md](consumidor-idempotente.md). La matriz de decisiones técnicas está en [decisiones.md](decisiones.md) y los resultados de las pruebas en [evidencias.md](evidencias.md).

![Diagrama de secuencia del consumidor idempotente](diagramas/secuencia-consumidor.png)

## 2. Desarrollo

### 2.1 Requisitos

- Linux con Docker en marcha.
- kind v0.33.0.
- kubectl entre 1.35 y 1.37 (el clúster es 1.36).
- `curl` y `jq`.
- `grpcurl`, solo para llamar a `CrearOrden` y para la demostración de evolución de esquema.
- Internet la primera vez, para descargar las imágenes y las dependencias del build.

Todos los comandos de este documento se corren desde la carpeta `practica3/`.

No es obligatorio exportar ninguna variable. Hay dos opcionales.

`KUBECONFIG` solo hace falta si se quiere un kubeconfig aparte para no tocar otros contextos. Si no se exporta, se usa el predeterminado. Si se usa, hay que exportarlo en cada terminal, desde antes de instalar:

```bash
export KUBECONFIG="$HOME/.kube/ticketera-p3.yaml"
```

`KUBE_CONTEXT` ya vale `kind-ticketera-p3` por defecto en `infra/install.sh`. Los scripts de `scripts/` usan en cambio el contexto actual, por eso en este documento se les pasa la variable en la misma línea. Para no escribirla cada vez se puede exportar:

```bash
export KUBE_CONTEXT=kind-ticketera-p3
```

### 2.2 Instalación

```bash
infra/install.sh
```

El script crea el clúster si no existe, carga las imágenes que falten, aplica los manifiestos en orden y registra la versión 1 de los tres esquemas. Al final muestra los pods.

Se puede repetir sin borrar nada. Al repetirlo, el productor vuelve a `ORDEN_ESQUEMA_VERSION=1`. Si una imagen de aplicación ya está en el nodo no se vuelve a cargar, así que después de reconstruirla hay que cargarla a mano (ver [config-p3.md](config-p3.md#8-crear-y-verificar-el-clúster)).

Si no existen la imagen del consumidor ni `consumer/Dockerfile`, el script lo avisa y omite el consumidor. En ese caso el volumen `pagos-ledger` queda en `Pending`, porque ningún pod lo usa.

### 2.3 Empezar de cero

```bash
kind delete cluster --name ticketera-p3
```

Esto borra también los volúmenes: se pierden los mensajes, los esquemas, las claves de Redis y el registro de cobros. Después se instala de nuevo como en la sección 2.2.

### 2.4 Verificación

**Pods.** Todos deben estar en `Running` y listos: `strimzi-cluster-operator`, `ticketera-entity-operator`, `ticketera-mixto-0`, `apicurio-registry`, `redis`, `productor-ordenes` y `consumidor-pagos`. Si la instalación omitió el consumidor, su pod no aparece y el último `rollout status` de más abajo responde que el Deployment no existe.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pods
```

**Kafka y tópicos.** El recurso `ticketera` y los tres `KafkaTopic` deben mostrar `READY True`.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get kafka
kubectl --context kind-ticketera-p3 -n ticketera-p3 get kafkatopic
```

**Deployments.**

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/apicurio-registry --timeout=180s
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/redis --timeout=180s
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/productor-ordenes --timeout=180s
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/consumidor-pagos --timeout=180s
```

**Reglas y subjects del Registry.** En una terminal se abre el port-forward y se deja corriendo:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/apicurio-registry 28080:8080
```

En otra:

```bash
curl -sS http://localhost:28080/apis/registry/v3/admin/rules/COMPATIBILITY
curl -sS http://localhost:28080/apis/ccompat/v7/subjects
```

La primera respuesta debe indicar `BACKWARD`. La segunda debe listar `ordenes.creadas-value`, `pagos.procesados-value` y `ordenes.dlq-value`.

Los comandos que usan herramientas de Kafka llevan `env KAFKA_HEAP_OPTS="-Xmx128m"` porque cada herramienta arranca otra JVM dentro del contenedor del broker, que comparte su límite de memoria, y sin esa variable heredaría el heap de 768 MiB del broker.

**Publicación de prueba.** Primero se anotan los offsets del tópico:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server localhost:9092 --topic ordenes.creadas
```

Después se publica la misma orden 100 veces. El script crea un Job en el clúster:

```bash
KUBE_CONTEXT=kind-ticketera-p3 scripts/publish-duplicates.sh
```

Imprime una línea JSON. Debe tener `confirmados` en 100 y los campos `particion`, `offsetInicial` y `offsetFinal`. Al volver a pedir los offsets, esa partición debe haber avanzado 100 y las otras dos deben seguir igual.

Con el consumidor desplegado, su avance se revisa con el consumer group `pagos`. La columna `LAG` en 0 indica que ya leyó todo:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 --describe --group pagos
```

Si en alguna partición `CURRENT-OFFSET` y `LAG` salen con `-`, es que el consumer group todavía no tiene un offset confirmado ahí. En un clúster nuevo es lo normal, porque el consumidor no confirmó nada hasta que le llegue un mensaje de esa partición.

**Consumidor.** El pod debe estar `Running` y `READY 1/1`:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pods -l app.kubernetes.io/name=consumidor-pagos
```

En el log tienen que aparecer las líneas `consumidor de pagos listo` y `particiones asignadas`. El log sale en JSON, pero el `grep` funciona igual:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos | grep -E "consumidor de pagos listo|particiones asignadas"
```

El resumen del registro de cobros se pide con la herramienta `cobros` que viene dentro de la imagen:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros resumen
```

Devuelve un JSON con `cobros`, `aprobados`, `rechazados`, `sinPublicar`, `reintentando` y `enDLQ`. Para saber si está procesando de verdad hay que mirar el `LAG` del consumer group `pagos` con el comando de más arriba. Que el pod esté `Ready` no alcanza.

**Mensaje que va a la DLQ.** La pasarela simulada falla siempre con las claves que empiezan con `falla-cobro-`. Se publica una orden con una clave así, usando el mismo script de las 100 publicaciones (si se repite la prueba hay que cambiar el final de la clave):

```bash
KUBE_CONTEXT=kind-ticketera-p3 scripts/publish-duplicates.sh --veces 3 --idempotency-key falla-cobro-dlq-01
```

El primer mensaje va a la DLQ y los otros dos se ignoran como duplicados. En el log del consumidor se ven los tres intentos del cobro y después el envío a la DLQ, con `tipoError` `COBRO_FALLIDO` e `intentos` 3:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos | grep -E "falló el cobro simulado|mensaje enviado a la DLQ"
```

Para ver el mensaje en `ordenes.dlq`, el offset final de la partición tiene que haber subido 1:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server localhost:9092 --topic ordenes.dlq
```

Y en el resumen del registro, `enDLQ` sube 1 y `cobros` no cambia:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros resumen
```

Entre la reserva de la clave y la publicación en la DLQ pasan unos 3 s, medidos en el log: el cobro se reintenta con una pausa de 1 s después del primer fallo y de 2 s después del segundo.

La parte de la clave que sigue a `falla-cobro-` cambia el resultado:

- Si justo después de `falla-cobro-` no hay un dígito del 1 al 9 (como en `falla-cobro-dlq-01`), el cobro falla siempre y la orden termina en la DLQ.
- Si justo después viene un dígito `n` del 1 al 9 (como en `falla-cobro-2-orden`), el cobro falla `n` veces. Con 1 o 2 fallos, al final aprueba y la orden se cobra. Con 3 o más, el consumidor se rinde al tercer intento y la orden también va a la DLQ, porque el máximo es de 3 intentos.

### 2.5 Acceso desde la máquina

Los servicios no se publican en puertos del equipo. Se usa `port-forward`, y cada comando se queda corriendo en su terminal.

Productor (gRPC, puerto local 25051):

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/productor-ordenes 25051:50051
```

Schema Registry (puerto local 28080):

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/apicurio-registry 28080:8080
```

Redis (puerto local 26379):

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 port-forward svc/redis 26379:6379
```

Si el pod del otro lado se elimina, el port-forward deja de responder y hay que abrirlo de nuevo.

### 2.6 Fallas y recuperación

Cada falla tiene síntoma, cómo confirmarlo, cómo recuperar y cuánto tarda. Los tiempos se midieron en una sola máquina. Sirven como referencia y no son una garantía: en otro equipo pueden ser distintos.

| Falla | Recuperación | Tiempo medido | Se pierden datos |
|---|---|---|---|
| [A. Pod del broker eliminado](#a-pod-del-broker-eliminado) | Automática | Unos 23 s | No |
| [B. KafkaTopic eliminado](#b-kafkatopic-eliminado) | Volver a aplicar el manifiesto y reiniciar el consumidor | Unos 3 s el tópico y unos 10 s el reinicio | Sí, los del tópico |
| [C. Pod de Apicurio eliminado](#c-pod-de-apicurio-eliminado) | Automática | Unos 26 s | No |
| [D. Pod de Redis eliminado](#d-pod-de-redis-eliminado) | Automática | Unos 6 s | No |
| [E. Esquema incompatible](#e-esquema-incompatible) | Corregir el esquema | Respuesta inmediata | No |
| [F. Claves de Redis borradas](#f-claves-de-redis-borradas) | No hace falta, el registro de cobros alcanza | Unos 7 s después de reiniciar el consumidor | No |
| [G. Consumidor reiniciado en pleno procesamiento](#g-consumidor-reiniciado-en-pleno-procesamiento) | Automática, el pod nuevo retoma la orden | 7 a 8 s | No |

Las fallas A a D, F y G se pueden provocar con el comando que aparece en cada una.

#### A. Pod del broker eliminado

Se provoca con:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete pod ticketera-mixto-0
```

**Síntoma.** El pod `ticketera-mixto-0` desaparece o no está listo. Es el único broker, así que mientras tanto no se puede publicar ni leer. Según el [contrato](contratos.md), si Kafka no confirma la escritura, `CrearOrden` responde `UNAVAILABLE` y el cliente reintenta con la misma `idempotency_key`.

**Cómo confirmarlo.**

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pod ticketera-mixto-0
```

**Cómo recuperar.** No hay que hacer nada: el operador de Strimzi vuelve a crear el pod. Se puede seguir con:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pod ticketera-mixto-0 -w
```

Cuando vuelve, se comprueba que `ordenes.creadas` sigue con sus 3 particiones y sus offsets:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --topic ordenes.creadas
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server localhost:9092 --topic ordenes.creadas
```

**Tiempo.** El pod vuelve a `Ready` en unos 23 s. Los mensajes siguen ahí porque el volumen `data-ticketera-mixto-0` se conserva. Apicurio no se reinicia y sus esquemas siguen.

**Con el consumidor corriendo.** El consumidor no se reinicia: sigue en `1/1` y con `RESTARTS` en 0. Mientras el broker no está, su log repite `error al leer de Kafka; franz-go reintenta`, con `connection refused` en el error. Se ve con:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pods -l app.kubernetes.io/name=consumidor-pagos
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos --tail=20
```

Unos 10 s después del borrado vuelve a aparecer la línea `particiones asignadas` y sigue procesando solo. El broker queda `Ready` en 20 a 25 s. No hay que hacer nada.

Que el consumidor esté `Ready` no significa que tenga conexión con Kafka: la sonda no revisa dependencias, así que durante la caída del broker el pod se ve igual de sano.

#### B. KafkaTopic eliminado

El ejemplo usa `ordenes-dlq`. **El borrado elimina el tópico y sus mensajes, y no se pueden recuperar.**

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete kafkatopic ordenes-dlq
```

**Síntoma.** El tópico desaparece y lo que intente escribir o leer en él falla.

**Cómo confirmarlo.** No aparece en ninguna de las dos listas:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get kafkatopic
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --list
```

**Cómo recuperar.**

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 apply -f infra/kafka/topics.yaml
kubectl --context kind-ticketera-p3 -n ticketera-p3 wait --for=condition=Ready kafkatopic/ordenes-dlq --timeout=60s
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --topic ordenes.dlq
```

**Tiempo.** Se recrea en unos 3 s, pero es un tópico nuevo y vacío, con otro `TopicId`.

Sobre los productores: uno que escribe en un tópico inexistente espera hasta `max.block.ms` antes de fallar, y el valor por defecto en Kafka es 60 s. El [productor de órdenes](../producer/README.md#productor-kafka) lo fija en la mitad de `ESPERA_CONFIRMACION`, con un máximo de 5000 ms. Con el valor por defecto de 10 s queda en 5000 ms. Sale del código y de su documentación, no se midió. El productor de órdenes solo escribe en `ordenes.creadas`, así que borrar `ordenes-dlq` no lo afecta.

**Con el consumidor corriendo.** Volver a crear el tópico no alcanza: el consumidor sigue en `1/1` y con `RESTARTS` en 0, pero no se recupera solo y hay que reiniciarlo. Hay tres casos, según el tópico que se borre. En los tres, el borrado elimina el tópico y sus mensajes.

*Caso `ordenes-creadas`.* El consumidor lee de este tópico.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete kafkatopic ordenes-creadas
kubectl --context kind-ticketera-p3 -n ticketera-p3 apply -f infra/kafka/topics.yaml
kubectl --context kind-ticketera-p3 -n ticketera-p3 wait --for=condition=Ready kafkatopic/ordenes-creadas --timeout=60s
```

El tópico queda listo en segundos, con otro `TopicId` y sin los datos. Pero el log del consumidor repite cada 5 s `error al leer de Kafka; franz-go reintenta`, con `UNKNOWN_TOPIC_ID` en las tres particiones, y no procesa nada. Se dejó más de 10 minutos y no se recuperó solo.

Para confirmarlo se mira ese log y el consumer group. En el `describe`, `CURRENT-OFFSET` y `LAG` salen con `-` mientras `LOG-END-OFFSET` es mayor que 0:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos --tail=20
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 --describe --group pagos
```

Se arregla reiniciando el consumidor, que tarda unos 10 s. Después procesa desde el offset 0 del tópico nuevo:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout restart deployment/consumidor-pagos
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/consumidor-pagos --timeout=180s
```

*Caso `pagos-procesados`.* El consumidor escribe en este tópico.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete kafkatopic pagos-procesados
kubectl --context kind-ticketera-p3 -n ticketera-p3 apply -f infra/kafka/topics.yaml
kubectl --context kind-ticketera-p3 -n ticketera-p3 wait --for=condition=Ready kafkatopic/pagos-procesados --timeout=60s
```

El tópico se vuelve a crear igual y el consumidor sigue en `1/1`. Cuando llega una orden, registra el cobro pero no puede publicar el `PagoProcesado`. En el log aparece cada 5 s `no se pudo terminar el mensaje; se reintenta el mismo sin confirmar su offset`, con el número de `intento` subiendo y un error que empieza con `publicar PagoProcesado en pagos.procesados (el cobro ya está registrado)` y termina en `UNKNOWN_TOPIC_ID`. Se dejó unos 16 minutos y no se recuperó solo.

Para confirmarlo, además del log, en el resumen del registro `sinPublicar` vale 1:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos --tail=20
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros resumen
```

El arreglo es el mismo reinicio. Unos 8 s después de arrancar, el consumidor publica el `PagoProcesado` pendiente. Entonces `sinPublicar` vuelve a 0 y `cobros` no cambia, porque el cobro ya estaba en el registro y no se repite:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout restart deployment/consumidor-pagos
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/consumidor-pagos --timeout=180s
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros resumen
```

*Caso `ordenes-dlq`.* El consumidor escribe en este tópico las órdenes que no puede procesar. Lo que pasa depende de si ya publicó ahí desde que arrancó. Primero, el caso en que sí publicó (por ejemplo, después de probar la DLQ con una clave `falla-cobro-`):

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete kafkatopic ordenes-dlq
kubectl --context kind-ticketera-p3 -n ticketera-p3 apply -f infra/kafka/topics.yaml
kubectl --context kind-ticketera-p3 -n ticketera-p3 wait --for=condition=Ready kafkatopic/ordenes-dlq --timeout=60s
```

El consumidor sigue en `1/1`. La próxima orden cuyo cobro falle ya no puede enviarse a la DLQ. En el log aparece `no se pudo terminar el mensaje; se reintenta el mismo sin confirmar su offset`, con el número de `intento` subiendo y el error `publicar en ordenes.dlq: UNKNOWN_TOPIC_ID`. La espera entre intentos sube hasta un máximo de 5 s. En el resumen del registro, `reintentando` vale 1, y el tópico nuevo queda sin mensajes. Se dejó más de 20 s con 8 intentos y no se recuperó solo.

Para confirmarlo se mira el log, el resumen y los offsets de `ordenes.dlq`, que mientras reintenta salen como `ordenes.dlq:0:0`:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos --tail=20
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros resumen
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec ticketera-mixto-0 -c kafka -- env KAFKA_HEAP_OPTS="-Xmx128m" \
  /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server localhost:9092 --topic ordenes.dlq
```

El arreglo es el mismo reinicio:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout restart deployment/consumidor-pagos
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/consumidor-pagos --timeout=180s
```

Unos 3 s después de arrancar el pod nuevo, el mensaje pendiente llega a la DLQ. `reintentando` vuelve a 0 y `cobros` no cambia, porque esa orden nunca se cobró: el cobro falló tres veces y la orden fue a la DLQ.

Si el consumidor nunca había publicado en `ordenes-dlq` desde que arrancó, el mismo borrado no lo afecta: publica en el tópico nuevo sin reiniciar.

**Regla general.** Cualquier tópico que el consumidor ya haya usado y que se borre y se recree obliga a volver a aplicar el manifiesto y reiniciar el consumidor. Lo que cambia es el síntoma:

| Tópico | Síntoma |
|---|---|
| `ordenes-creadas` | El log repite `UNKNOWN_TOPIC_ID` al leer y el consumidor no procesa |
| `pagos-procesados` | En el resumen, `sinPublicar` vale 1 |
| `ordenes-dlq` | En el resumen, `reintentando` vale 1 |

En los tres casos el `Ready` del consumidor no avisa del problema, porque la sonda no revisa Kafka. Hay que mirar el log y el consumer group.

#### C. Pod de Apicurio eliminado

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete pod -l app.kubernetes.io/name=apicurio-registry
```

**Síntoma.** El Registry no responde mientras arranca el pod nuevo.

**Cómo confirmarlo.**

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pods -l app.kubernetes.io/name=apicurio-registry
```

**Cómo recuperar.** El Deployment crea otro pod solo.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 wait --for=condition=Ready pod -l app.kubernetes.io/name=apicurio-registry --timeout=180s
```

Para revisar que los esquemas siguen, se abre otra vez el port-forward de la sección 2.5 y se consulta:

```bash
curl -sS http://localhost:28080/apis/ccompat/v7/subjects
```

**Tiempo.** Vuelve a `Ready` en unos 26 s. Los subjects siguen porque están guardados en Kafka (`kafkasql`) y no en el pod.

#### D. Pod de Redis eliminado

Antes de provocarla se anota cuántas claves hay:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/redis -- redis-cli dbsize
```

Se provoca con:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete pod -l app.kubernetes.io/name=redis
```

**Síntoma.** Redis no responde mientras arranca el pod nuevo.

**Cómo confirmarlo.**

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pods -l app.kubernetes.io/name=redis
```

**Cómo recuperar.** El Deployment crea otro pod solo.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 wait --for=condition=Ready pod -l app.kubernetes.io/name=redis --timeout=120s
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/redis -- redis-cli dbsize
```

`dbsize` debe dar el mismo número de claves que antes de borrar el pod.

**Tiempo.** Vuelve a `Ready` en unos 6 s. Las claves siguen porque Redis guarda un archivo AOF (`appendfsync everysec`) en el volumen `redis-data`.

#### E. Esquema incompatible

**Síntoma.** Al registrar una versión nueva, el Registry responde HTTP 409 con el mensaje `Incompatible artifact ... [AVRO]`.

El ejemplo es [OrdenCreada-monto-string.avsc](../schemas/incompatible/OrdenCreada-monto-string.avsc), que cambia `monto` de `long` a `string`. Con el port-forward del Registry abierto, este comando intenta registrarlo:

```bash
jq -Rs '{schema: .}' schemas/incompatible/OrdenCreada-monto-string.avsc |
  curl -sS -i -X POST -H 'Content-Type: application/vnd.schemaregistry.v1+json' --data-binary @- \
  http://localhost:28080/apis/ccompat/v7/subjects/ordenes.creadas-value/versions
```

**Cómo confirmarlo.** Se consulta la regla y se pregunta si el esquema es compatible, sin registrarlo:

```bash
curl -sS http://localhost:28080/apis/registry/v3/admin/rules/COMPATIBILITY
jq -Rs '{schema: .}' schemas/incompatible/OrdenCreada-monto-string.avsc |
  curl -sS -X POST -H 'Content-Type: application/vnd.schemaregistry.v1+json' --data-binary @- \
  http://localhost:28080/apis/ccompat/v7/compatibility/subjects/ordenes.creadas-value/versions/latest
```

La regla es `BACKWARD` y la segunda respuesta es `{"is_compatible":false}`.

**Cómo recuperar.** El esquema rechazado no queda guardado, así que no hay que deshacer nada. Se comprueba que la lista de versiones no cambió, se corrige el `.avsc` y se registra de nuevo.

```bash
curl -sS http://localhost:28080/apis/ccompat/v7/subjects/ordenes.creadas-value/versions
```

**Tiempo.** El rechazo llega en la respuesta de la misma petición.

**BACKWARD y FORWARD.** `BACKWARD` pide que un lector con el esquema nuevo pueda leer los datos escritos con el anterior. `FORWARD` es al revés: que un lector con el esquema anterior pueda leer los datos escritos con el nuevo. La regla del Registry es `BACKWARD`, así que no revisa por sí sola lo segundo.

| Cambio | Con BACKWARD |
|---|---|
| Campo nuevo con default | Compatible |
| Campo nuevo sin default | Incompatible |
| Quitar un campo | Compatible |
| `long` a `float` o `double` | Compatible |
| `long` a `string` o `int` | Incompatible |
| Renombrar un campo sin `aliases` ni default | Incompatible |

`OrdenCreada-v2` agrega `metodoPago` opcional con default `null`. Por eso cumple las dos direcciones: un consumidor que lee con v1 puede seguir procesando órdenes escritas con v2.

**Demostración completa.** [schema-evolution.sh](../scripts/schema-evolution.sh) hace el recorrido entero y se detiene en la primera comprobación que falle:

1. Revisa que la regla efectiva de `ordenes.creadas-value` sea `BACKWARD`.
2. Publica una orden con el productor en v1 y revisa el id de esquema del mensaje.
3. Comprueba que v2 es compatible y la registra.
4. Pasa el productor a v2 y publica otra orden.
5. Comprueba que el consumidor procesó las dos sin reiniciarse ni mandar nada a `ordenes.dlq`.
6. Intenta registrar el esquema incompatible, recibe el 409 y revisa que la última versión siga siendo v2.

```bash
KUBE_CONTEXT=kind-ticketera-p3 scripts/schema-evolution.sh
```

Necesita `curl`, `jq`, `grpcurl`, `od`, el productor desplegado y el pod del consumidor. Sin consumidor se usa `--sin-consumidor` y el paso 5 queda pendiente. Sale con 0 si todo se cumplió, con 1 si una comprobación falló y con 2 si faltaba algo para empezar. Las respuestas quedan en `evidence/schema-evolution/<fecha-hora>/`.

El script deja el productor en v2 y la versión 2 registrada. Para que el productor vuelva a v1:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 set env deployment/productor-ordenes ORDEN_ESQUEMA_VERSION=1
```

#### F. Claves de Redis borradas

Redis guarda la clave `pagos:idempotency:<idempotencyKey>` de cada orden, pero la prueba de que una orden ya se cobró es el registro de cobros. Si la clave desaparece, el registro tiene que impedir el segundo cobro.

Se prueba con [test-duplicates.sh](../scripts/test-duplicates.sh). Publica 100 veces la misma orden, detiene al consumidor en `despues-de-cobro`, borra la clave de Redis y mata el pod. **Reinicia el consumidor y borra una clave de Redis, así que solo se corre en el clúster de laboratorio.**

```bash
KUBE_CONTEXT=kind-ticketera-p3 scripts/test-duplicates.sh --punto despues-de-cobro --borrar-redis
```

**Síntoma.** Desde afuera no se nota nada: el consumidor sigue `1/1` y procesa. Lo que se podría temer es un cobro repetido.

**Cómo confirmarlo.** El script termina en 0 y deja en `evidence/duplicates/<fecha-hora>/` lo que comprobó:

- un solo cobro de la orden en el registro de cobros;
- un solo `PagoProcesado` en `pagos.procesados`;
- nada de la orden en `ordenes.dlq`;
- la clave de Redis de nuevo en `COMPLETADO`.

Para mirar o borrar la clave a mano se usa `redis-cli` dentro del pod de Redis. El Deployment se llama `redis`, el contenedor también y no pide contraseña. La `idempotencyKey` es la que se pasó al publicar. El script usa `dup-<punto>-<fecha-hora>` y la deja en `evidence/duplicates/<fecha-hora>/<punto>/clave.txt`.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/redis -c redis -- redis-cli GET pagos:idempotency:<clave>
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/redis -c redis -- redis-cli TTL pagos:idempotency:<clave>
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/redis -c redis -- redis-cli DEL pagos:idempotency:<clave>
```

`GET` devuelve `COMPLETADO|<ordenId>|<huella>` cuando la orden terminó, y `TTL` los segundos que le quedan a la clave, hasta 86400. `DEL` devuelve 1 si la clave existía y 0 si no.

**Cómo recuperar.** No hay que hacer nada. Sin la clave, el consumidor la vuelve a reservar, encuentra el cobro en el registro y no cobra otra vez.

**Tiempo.** Unos 7 s después de reiniciar el consumidor.

**Evidencia.** La corrida `evidence/duplicates/20261215-110528/` usó este mismo comando con 100 publicaciones. El script borró la clave mientras el consumidor estaba detenido después de cobrar (`DEL` = 1, en `despues-de-cobro/redis-del.txt`) y mató el pod. El pod nuevo dejó exactamente 1 cobro y 1 `PagoProcesado` con el mismo `pagoId`, nada en `ordenes.dlq`, la clave otra vez en `COMPLETADO` y el grupo `pagos` sin pendientes. Es la fila K5 de [evidencias.md](evidencias.md). El caso también lo cubre la prueba unitaria `TestClaveBorradaDeRedisNoCobraOtraVez` de [procesador_test.go](../consumer/internal/procesador/procesador_test.go). El caso inverso lo cubre `TestRegistroPerdidoConRedisCompletadoNoCobra`: el registro de cobros se pierde y Redis sigue en `COMPLETADO`.

#### G. Consumidor reiniciado en pleno procesamiento

Para probar qué pasa si el consumidor cae a mitad de una orden hay tres puntos de falla, que se arman con variables de entorno del Deployment:

| Punto | Dónde se detiene el consumidor |
|---|---|
| `antes-de-cobro` | Con la clave reservada en Redis, sin cobro |
| `despues-de-cobro` | Con el cobro en el registro, sin `PagoProcesado` ni commit del offset |
| `antes-de-commit` | Con el `PagoProcesado` publicado y la clave en `COMPLETADO`, sin commit del offset |

Cada punto se dispara una sola vez por clave y punto, aunque el pod se reinicie con la misma configuración. Cambiar el entorno del Deployment recrea el pod. Para armar uno:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 set env deployment/consumidor-pagos PAGOS_FAILPOINT=<punto> PAGOS_FAILPOINT_CLAVE=<clave>
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/consumidor-pagos --timeout=180s
```

**Síntoma.** Se publica una orden con esa clave y el consumidor se queda detenido, sin confirmar el offset, en el punto elegido. Se publica con el mismo script de las 100 publicaciones:

```bash
KUBE_CONTEXT=kind-ticketera-p3 scripts/publish-duplicates.sh --veces 3 --idempotency-key <clave>
```

**Cómo confirmarlo.** En el log aparece `FAILPOINT alcanzado`:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos | grep "FAILPOINT alcanzado"
```

**Cómo recuperar.** Se mata el pod sin esperar, como si cayera de golpe, y el Deployment crea otro:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 delete pod -l app.kubernetes.io/name=consumidor-pagos --grace-period=0 --force
kubectl --context kind-ticketera-p3 -n ticketera-p3 rollout status deployment/consumidor-pagos --timeout=180s
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros orden --clave <clave>
```

El pod nuevo termina de procesar la orden en 7 a 8 s, con exactamente un cobro y un `PagoProcesado`. Por eso la respuesta de `cobros orden` debe mostrar `cobros` en 1. Mientras un pod procesa una clave, un lease en Redis evita que otro pod procese la misma. Dura `LEASE_PROCESAMIENTO`, 30 s por defecto.

Al terminar se desarma el failpoint, porque las variables quedan en el Deployment:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 set env deployment/consumidor-pagos PAGOS_FAILPOINT- PAGOS_FAILPOINT_CLAVE-
```

El mismo recorrido, con las comprobaciones completas, lo hace `scripts/test-duplicates.sh` con `--punto antes-de-cobro`, `--punto despues-de-cobro` o `--punto antes-de-commit`. Sin `--punto` corre los tres seguidos.

**Evidencia.** La corrida `evidence/duplicates/20261215-093838/` usó los tres puntos, con 100 publicaciones de la misma orden en cada uno. En `resumen.txt`, cada punto quedó así:

- el offset no avanzó mientras el consumidor estaba detenido;
- el pod nuevo vació el grupo `pagos`;
- 1 cobro y 1 `PagoProcesado` con el mismo `pagoId`;
- nada en `ordenes.dlq`;
- la clave de Redis quedó en `COMPLETADO`, con un TTL de unos 86330 s.

Cada carpeta de punto guarda la clave usada, el log del pod que cayó, el estado del grupo antes, durante y después del failpoint, y la salida de `cobros orden`. Las filas K2 a K4 de [evidencias.md](evidencias.md) resumen estos resultados.

### 2.7 Si algo no arranca

Se revisa en este orden. En los dos comandos del medio se cambia `<pod>` por el nombre que aparece en el primero.

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 get pods
kubectl --context kind-ticketera-p3 -n ticketera-p3 describe pod <pod>
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs <pod>
kubectl --context kind-ticketera-p3 -n ticketera-p3 get events --sort-by=.lastTimestamp
```

Si el contenedor ya se reinició, `logs <pod> --previous` muestra el log anterior.

| Lo que se ve | Qué revisar |
|---|---|
| Kafka o un tópico no llega a `Ready` | `describe kafka ticketera`, `describe kafkatopic <nombre>` y `logs deployment/strimzi-cluster-operator` |
| `ImagePullBackOff` o `ErrImagePull` | La imagen no está en el nodo: cargarla como indica [config-p3.md](config-p3.md#8-crear-y-verificar-el-clúster) |
| `pagos-ledger` en `Pending` sin consumidor | Es normal, se enlaza cuando existe el pod que lo usa |
| El contexto `kind-ticketera-p3` no existe | Revisar `KUBECONFIG`, o ejecutar `kind export kubeconfig --name ticketera-p3` |
| Un pod se queda en `ContainerCreating` | Mirar los eventos con `describe pod <pod>`, como se explica más abajo |

**Pod en `ContainerCreating`.** El pod todavía no tiene contenedor, así que `logs` no sirve. La causa aparece en la sección `Events` del `describe`:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 describe pod <pod>
```

Si el evento es `FailedCreatePodSandBox` y el mensaje dice `user group ... is specified without user`, el problema está en el `securityContext` del manifiesto. Pasa cuando `runAsGroup` se pone en el `securityContext` del pod y `runAsUser` solo en el del contenedor: el `runAsGroup` queda sin un usuario definido en su mismo nivel. En [consumidor-pagos.yaml](../infra/apps/consumidor-pagos.yaml) quedó así: `runAsUser` y `runAsGroup` van juntos en el `securityContext` del contenedor y el del pod solo tiene `fsGroup`. Si hay que tocarlo, usuario y grupo se dejan en el mismo nivel y se vuelve a aplicar el manifiesto.

**`Ready` no prueba que el consumidor procese.** La sonda de `consumidor-pagos` solo dice que terminó de arrancar y no revisa Kafka ni Redis. Con el pod en `1/1` puede estar sin leer nada, por ejemplo si perdió la conexión con Kafka. Para saber si procesa hay que mirar el log y el `LAG` del consumer group `pagos`, con los comandos de la sección 2.4:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 logs deploy/consumidor-pagos --tail=20
```

Si el log repite errores o el `LAG` no baja, no está procesando, aunque el pod siga `Ready`.

Cuando la causa ya está resuelta, `infra/install.sh` se puede volver a correr.

## 3. Conclusiones

La instalación se hace con un solo script y se puede repetir. Si se elimina el pod del broker, de Apicurio o de Redis, se recupera solo y conserva sus datos, porque estos viven en volúmenes o en tópicos de Kafka. Borrar un `KafkaTopic` es distinto: el tópico se puede volver a crear en segundos, pero los mensajes se pierden. Además, que el consumidor esté `Ready` no prueba que esté procesando: si se recrea un tópico hay que mirar el log del consumidor y reiniciarlo. Y la regla `BACKWARD` rechaza un cambio incompatible antes de que llegue a usarse.

Hay un solo broker y todo está en un solo nodo, así que el sistema no tiene alta disponibilidad y borrar el clúster borra los datos.
