# Trazas, Kafka e infraestructura

Parte del integrante 3 en la práctica 6 (tareas T13 a T18): Pagos instrumentado, clúster con Kafka, Collector de OpenTelemetry, Jaeger, lag del consumer group y recuperación de fallas de trazas.

## Índice

1. [Introducción](#1-introducción)
2. [Camino de una traza](#2-camino-de-una-traza)
3. [Levantar el entorno](#3-levantar-el-entorno)
4. [Collector y Jaeger](#4-collector-y-jaeger)
5. [Muestreo](#5-muestreo)
6. [Lag de Pagos](#6-lag-de-pagos)
7. [Fallas y recuperación](#7-fallas-y-recuperación)
8. [Decisiones técnicas](#8-decisiones-técnicas)
9. [Estado y limitaciones](#9-estado-y-limitaciones)
10. [Conclusiones](#10-conclusiones)

## 1. Introducción

Una compra pasa por gRPC (Órdenes a Inventario) y por Kafka (Órdenes a Pagos). En gRPC el contexto viaja en la metadata; en Kafka nadie espera respuesta, así que el contexto tiene que ir dentro del mensaje o la traza se corta. Este documento explica cómo Pagos continúa esa traza, cómo llega a Jaeger y qué hacer cuando deja de llegar.

Nombres, puertos y métricas: [contrato de integración](contrato-integracion.md). Detalle del servicio: [README de Pagos](../servicios/pagos/README.md).

## 2. Camino de una traza

```mermaid
sequenceDiagram
    participant O as Órdenes
    participant I as Inventario
    participant K as Kafka
    participant P as Pagos
    participant C as Collector
    participant J as Jaeger
    O->>I: ReservarAsiento (traceparent en la metadata)
    I-->>O: reserva
    O->>K: OrdenCreada (traceparent en los headers)
    K->>P: OrdenCreada
    Note over P: process ordenes.creadas (CONSUMER)<br/>cobrar orden (manual)
    P->>K: PagoProcesado (traceparent en los headers)
    par OTLP/gRPC, en segundo plano
        O-->>C: spans
        I-->>C: spans
        P-->>C: spans
    end
    C->>J: lotes de spans (OTLP/gRPC)
```

El header `traceparent` tiene cuatro partes: `00-<trace_id>-<span_id>-<marca>`. Pagos hace tres cosas con él:

1. Lo extrae de los headers del mensaje.
2. Abre el span `process ordenes.creadas` con ese contexto como **padre remoto**. Por eso conserva el `trace_id`, en lugar de empezar una traza nueva enlazada a la primera.
3. Al publicar el resultado escribe un `traceparent` nuevo, con el mismo `trace_id` y su propio `span_id`.

Los logs toman el `trace_id` y el `span_id` del span activo, no del mensaje: un log escrito durante el cobro apunta al span `cobrar orden`.

## 3. Levantar el entorno

| Herramienta | Versión probada |
|---|---|
| Docker con el plugin `buildx` | 29.9.0 y 0.39.1 |
| kind | 0.33.0 (Kubernetes 1.36.4) |
| kubectl | 1.36.4 |
| Helm | 4.3.3 |
| curl y jq | cualquiera |

Desde `practica6/`:

```bash
scripts/levantar.sh                              # imágenes, clúster, Kafka, trazas y servicios
export KUBECONFIG=~/.kube/ticketera-p6.yaml
scripts/probar-traza.sh                          # compra sintética: debe terminar en "Correcto"
```

`levantar.sh` solo llama a los demás en orden. Cada uno se puede repetir por separado:

| Script | Qué hace |
|---|---|
| `construir-imagenes.sh` | Construye `ticketera/<servicio>:p6` |
| `crear-cluster.sh` | Crea el clúster, o arranca el nodo si estaba detenido |
| `instalar-kafka.sh` | Strimzi, broker, tópicos y Kafka Exporter |
| `instalar-trazas.sh` | Jaeger y el Collector |
| `desplegar-servicios.sh` | Apicurio, Redis, PostgreSQL, esquemas y servicios |

Para apagar sin perder nada: `docker stop ticketera-p6-control-plane`. Para volver: `scripts/crear-cluster.sh`. Jaeger guarda en memoria, así que las trazas sí se pierden.

Ver Jaeger directamente: `kubectl -n observability port-forward svc/jaeger 16686` y abrir `http://localhost:16686`.

### Memoria

Con los tres servicios, Kafka, el Collector y Jaeger, el nodo usa **3,1 GB**. Falta sumar Prometheus, Alertmanager, Grafana, Loki y Alloy. En una computadora de 8 GB hay que cerrar el navegador, y **no conviene compilar imágenes con el clúster encendido**: en el ensayo, esa combinación agotó la memoria y construir la imagen de Pagos tardó siete minutos.

## 4. Collector y Jaeger

Los dos se instalan con Helm y los values están en [`infra/helm/`](../infra/helm/). Las versiones de los charts están fijadas en `scripts/lib/comun.sh`.

| Etapa del Collector | Configuración | Motivo |
|---|---|---|
| Receptor `otlp` | Solo gRPC, 4317 | Un único protocolo: un puerto equivocado falla de inmediato |
| `memory_limiter` | 80 % del límite del pod | Rechaza datos antes de que el pod muera por memoria |
| `batch` | 2 s o 512 spans | Menos envíos a Jaeger, y en la demostración la traza aparece en segundos |
| Exportador `otlp_grpc/jaeger` | Cola de 1000 y reintentos por 5 minutos | Un reinicio de Jaeger no pierde lo que está en la cola |

Los servicios no envían directo a Jaeger. Con el Collector en medio, cambiar de destino o de política no obliga a tocar los tres servicios.

Salud del Collector en Prometheus:

| Métrica | Qué indica |
|---|---|
| `otelcol_receiver_accepted_spans` | Spans que llegan de los servicios |
| `otelcol_exporter_sent_spans` | Spans que Jaeger aceptó |
| `otelcol_exporter_queue_size` | Si crece, Jaeger no responde |

Que el Collector envíe un span no prueba que se pueda consultar. Por eso `probar-traza.sh` le pregunta a la API de Jaeger.

## 5. Muestreo

**Política:** `parentbased_traceidratio` con `1.0`: se guardan todas las trazas. Órdenes decide al empezar la compra y la decisión viaja en la marca del `traceparent` (`01` guardar, `00` no guardar). Inventario y Pagos la respetan, así que una compra se guarda completa o no se guarda.

**Por qué 100 %:** el tráfico es de pocas compras por segundo, y en la calificación hay que poder abrir cualquier compra. Pagos genera 3 spans por compra y Jaeger guarda las últimas 20 000 trazas.

**Qué se pierde al bajarlo.** La decisión se toma al principio, cuando nadie sabe si la compra va a fallar. Con 10 % se pierden 9 de cada 10 errores, y un caso raro puede no aparecer nunca. Además, el salto de log a traza deja de funcionar para las compras descartadas: sus logs conservan el `trace_id`, pero Jaeger no tiene nada que mostrar. Las métricas no cambian, porque se cuentan aparte.

**Cómo decidir cuánto muestrear:**

1. Calcular el volumen: compras por segundo × spans por compra × tamaño del span × retención.
2. Bajar la tasa hasta que ese volumen quepa en el almacenamiento.
3. Comprobar que quedan ejemplos suficientes del caso más raro que interesa. Con 100 compras por segundo, 1 % de errores y 10 % de muestreo queda un error cada 10 segundos; con 1 compra por segundo, uno cada 17 minutos.

Si hiciera falta conservar todos los errores con poco volumen, la opción es el muestreo al final (*tail sampling*) en el Collector: decide con la traza completa, a cambio de guardar en memoria todas las trazas en curso. Aquí no se justifica.

Para cambiarlo: `OTEL_TRACES_SAMPLER_ARG` en `infra/apps/configuracion.yaml`, aplicar y reiniciar los tres servicios.

## 6. Lag de Pagos

El lag es el último offset del tópico menos el último offset que Pagos confirmó: cuántas compras esperan cobro. Lo publica el **Kafka Exporter de Strimzi**, que lee ambos offsets del broker. Así el lag se ve aunque Pagos esté caído, que es justo cuando importa; una métrica publicada por Pagos desaparecería con él.

```promql
sum by (consumergroup, topic) (kafka_consumergroup_lag{consumergroup="pagos", topic="ordenes.creadas"})
```

Cardinalidad: un grupo y tres particiones, porque `groupRegex` y `topicRegex` acotan lo que se publica.

`scripts/probar-lag.sh` lo demuestra: detiene Pagos, publica 30 compras y lo restaura. Resultado del ensayo: 0, 30, 0.

## 7. Fallas y recuperación

El diagnóstico se hace en Grafana. `scripts/fallas.sh` provoca y corrige cada caso.

### Collector detenido

| Paso | Qué se ve |
|---|---|
| Síntoma | Hay métricas y logs nuevos, pero ninguna traza nueva de **ningún** servicio |
| Confirmar | `up{job="otel-collector"} or absent(up{job="otel-collector"}) - 1` vale 0 |
| Explicar | `sum by (service) (rate(ticketera_trace_exports_total{result="error"}[5m]))` sube, y en Loki aparece `OpenTelemetry no pudo exportar las trazas` |
| Corregir | `scripts/fallas.sh collector-restaurar`; si cambió la configuración, `scripts/instalar-trazas.sh` |
| Verificar | `scripts/probar-traza.sh` |

Las compras se siguen cobrando: exportar trazas ocurre en segundo plano. Las trazas de ese intervalo se pierden, porque el SDK abandona cada lote a los 10 segundos.

### Endpoint OTLP equivocado en un servicio

| Paso | Qué se ve |
|---|---|
| Síntoma | Las trazas llegan, pero les falta el tramo de **un** servicio |
| Confirmar | El Collector está sano y solo ese servicio tiene `ticketera_trace_exports_total{result="error"}` |
| Explicar | `{namespace="ticketera", app="pagos", level="ERROR"} \| json`: el campo `endpoint` muestra el destino equivocado |
| Corregir | `scripts/fallas.sh otlp-restaurar pagos` |
| Verificar | `scripts/probar-traza.sh` |

La diferencia entre los dos casos es el alcance: si faltan todos los servicios es el Collector; si falta uno, es su endpoint.

### Pagos lento o con errores

```bash
scripts/fallas.sh latencia pagos 1500ms    # el span "cobrar orden" pasa de 2 ms a 1,5 s
scripts/fallas.sh errores pagos 0.3        # cerca del 30 % de las órdenes va a la DLQ
scripts/fallas.sh latencia pagos 0s; scripts/fallas.sh errores pagos 0
```

El log `WARN` de la compra dice qué variable provocó la falla. Pagos cobra de una en una, así que con latencia también sube el lag.

## 8. Decisiones técnicas

| Decisión | Por qué | Alternativa descartada |
|---|---|---|
| kind con un solo nodo | Es lo que el grupo usó en las prácticas 3 y 5; cada nodo extra cuesta memoria | minikube |
| Pagos parte del consumidor de la práctica 3 | Ya consume Kafka con idempotencia y DLQ | El Pagos de la práctica 5: recibe gRPC y no consume Kafka |
| Continuar la traza del productor, no enlazarla | El enunciado pide una sola traza, y cada mensaje se procesa por separado | *Span links*: sirven cuando un consumidor procesa lotes de muchas trazas |
| Propagación propia en 25 líneas | Se ve y se explica qué se lee y qué se escribe | El plugin `kotel` de franz-go: una dependencia más |
| Un span por intento | Si un mensaje queda atascado, cada intento fallido ya se puede ver | Un span para todo: no llega a Jaeger hasta que termina |
| Lag desde el Kafka Exporter | Sigue disponible con Pagos caído | Calcularlo dentro de Pagos |
| Reconexión con el Collector cada 5 s como máximo | Con el valor por defecto de gRPC, Pagos seguía sin entregar trazas más de 30 s después de restaurar el Collector | Reiniciar Pagos después de cada caída |
| Jaeger en memoria | No necesita Elasticsearch | Almacenamiento persistente |

**¿Por qué el id del usuario o de la orden no es una etiqueta de Prometheus?** Cada valor distinto crea una serie nueva que ocupa memoria. Un histograma con 11 buckets crea 14 series por combinación: con 10 000 usuarios serían 140 000 series por método y código. El id va en los logs y en los atributos del span, que no se indexan así.

## 9. Estado y limitaciones

Resultados y comandos del ensayo: [ensayo del 22/12](evidencias/ensayo-trazas-kafka-20261222.md).

- **Falta la compra completa.** Órdenes e Inventario corren con la versión de prácticas anteriores, que no emite trazas. Hoy está probada la propagación por Kafka con el emisor sintético, no la compra real. Cuando los dos estén instrumentados: `scripts/probar-traza.sh <trace_id>`, que exige los tres servicios.
- **Faltan las capturas de Grafana.** Las consultas de la sección 7 se probaron contra Prometheus; las de Loki, no, porque aún no está instalado.
- Si Kafka entrega un mensaje sin `traceparent`, Pagos empieza una traza nueva. No es una falla de Pagos: el productor no está instrumentado.
- Un solo broker y una réplica por tópico: no hay alta disponibilidad.

## 10. Conclusiones

- **En Kafka la traza no se propaga sola.** Si el `traceparent` no va en los headers, cada servicio se ve bien por separado y la compra aparece partida en dos.
- **El alcance de lo que falta indica la causa.** Un servicio sin trazas apunta a su configuración; todos, al Collector.
- **Restaurar un componente no siempre restaura la señal.** El Collector volvía en un segundo, pero Pagos tardaba mucho más en reconectarse. Solo se notó porque la prueba exigía una traza nueva y completa, no un pod en `Running`.
