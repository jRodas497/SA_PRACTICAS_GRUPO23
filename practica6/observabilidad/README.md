# Observabilidad: logs y Grafana

Configuración como código de Loki, Grafana Alloy y Grafana para el clúster de la práctica 6. Todo va al namespace `observability`. Los nombres de etiquetas, UIDs y endpoints salen del [contrato de integración](../docs/contrato-integracion.md). Por qué está hecho así, consultas LogQL, cardinalidad y evidencia: [Inventario, logs y Grafana](../docs/logs-y-grafana.md).

| Ruta | Contenido |
|---|---|
| `loki/values.yaml` | Values del chart `grafana/loki` 7.7.0: Loki 3.6.11 monolítico (single binary), filesystem, retención de 72 h, sin gateway ni cachés |
| `alloy/values.yaml` | Values del chart `grafana/alloy` 1.17.0: DaemonSet, permisos solo sobre pods, logs y namespaces |
| `alloy/config.alloy` | Pipeline de Alloy: descubre los pods de su nodo, etiqueta `namespace`, `app` y `level`, y manda a Loki |
| `alloy/logs-sinteticos.yaml` | Emisor de logs de prueba en `ticketera`, para probar la recolección sin los servicios |
| `grafana/datasources.yaml` | Datasources `prometheus`, `loki`, `jaeger` y `alertmanager`, con los saltos log → traza y traza → logs |
| `grafana/dashboards/*.json` | Dashboards `ticketera-servicios`, `ticketera-kubernetes` y `ticketera-negocio` |
| `grafana/generar-dashboards.py` | Genera esos JSON: un cambio de panel o consulta se hace aquí y se corre `python3 observabilidad/grafana/generar-dashboards.py observabilidad/grafana/dashboards` |
| `grafana/kustomization.yaml` | Envuelve datasources y dashboards en ConfigMaps que carga el sidecar de Grafana |
| `grafana/values-kube-prometheus-stack.yaml` | Lo que necesita el Grafana del kube-prometheus-stack para cargar esos ConfigMaps |

## Logs: Loki y Alloy

```bash
cd practica6
scripts/instalar-logs.sh
```

El script usa el kubeconfig de la práctica (`~/.kube/ticketera-p6.yaml`) y se niega a correr en otro contexto. Instala o actualiza los dos charts con su versión fija, guarda `config.alloy` en el ConfigMap `alloy-config` y aplica los ConfigMaps de Grafana. `scripts/levantar.sh` lo llama después de Jaeger y el Collector. Después de cambiar `config.alloy` basta con volver a correrlo: el sidecar del chart recarga Alloy.

Recorrido de una línea:

1. El contenedor escribe una línea JSON en stdout.
2. `discovery.kubernetes` encuentra el pod (solo `ticketera`, `kafka` y `observability`, y solo en el nodo de ese Alloy) y `discovery.relabel` le pone `namespace` y `app` (la etiqueta `app.kubernetes.io/name` del pod; si falta, `app`; si falta, el contenedor).
3. `loki.source.kubernetes` lee el log por la API de Kubernetes.
4. `loki.process` saca `level` del JSON, lo pasa a mayúsculas (`info` queda `INFO` y `warning` queda `WARN`) y lo vuelve etiqueta. `stage.label_keep` asegura que a Loki solo lleguen `namespace`, `app` y `level`.
5. `loki.write` lo manda a `http://loki.observability.svc.cluster.local:3100`.

`trace_id`, `span_id` y los ids de negocio no son etiquetas: cada valor crearía un stream nuevo. Quedan en la línea y se filtran con LogQL:

```logql
{namespace="ticketera", app="inventario", level="ERROR"}
{namespace="ticketera", app="inventario"} | json | trace_id="4bf92f3577b34da6a3ce929d0e0e4736"
sum by (app, level) (count_over_time({namespace="ticketera"} [1m]))
```

## Grafana: datasources y dashboards

Grafana es el del kube-prometheus-stack, instalado también con `-f observabilidad/grafana/values-kube-prometheus-stack.yaml`. Ese archivo deja los sidecars mirando las etiquetas `grafana_datasource` y `grafana_dashboard` y apaga los datasources que trae el chart: el de Prometheus usa el mismo UID `prometheus`, y el de Alertmanager se apaga con él, así que `datasources.yaml` lo vuelve a definir. Los ConfigMaps los aplica `scripts/instalar-logs.sh`; a mano:

```bash
kubectl apply -k observabilidad/grafana
```

| UID | Tipo | URL | Correlación |
|---|---|---|---|
| `prometheus` | Prometheus | `http://prometheus-operated.observability.svc.cluster.local:9090` | |
| `loki` | Loki | `http://loki.observability.svc.cluster.local:3100` | Campo derivado `trace_id`: enlace a la traza en `jaeger` |
| `jaeger` | Jaeger | `http://jaeger.observability.svc.cluster.local:16686` | Botón "Related logs" de cada span: `{namespace="ticketera"} \|= "<trace_id>"` en `loki`, los logs de toda la traza |
| `alertmanager` | Alertmanager | `http://alertmanager-operated.observability.svc.cluster.local:9093` | Alertas recibidas, grupos y silencios en Alerting |

`prometheus-operated` y `alertmanager-operated` son los Services que el Prometheus Operator crea, así que no dependen del nombre del release.

El salto traza → logs usa una consulta propia y no la etiqueta `service.name`: Jaeger guarda el nombre del servicio aparte de las etiquetas del span, Grafana no la encuentra para armar `{app="..."}` y, sin ninguna etiqueta, no muestra el botón. El ensayo del 23/12 lo encontró así. La URL de Jaeger supone el release `jaeger` del chart `jaegertracing/jaeger` 4.13.1 (Jaeger 2.20.0, fijado en `scripts/lib/comun.sh`): desde la 2.21 Jaeger ya no atiende `/api/services` y el datasource falla.

Dashboards (todos enlazados entre sí desde el menú "Tableros de la Ticketera"):

| UID | Paneles | Variables |
|---|---|---|
| `ticketera-servicios` | Peticiones por segundo, errores (%) con el umbral de 5 % (todo lo que no es `OK`, como dice el contrato), p50/p95/p99 por método, respuestas por código, logs por nivel, advertencias y errores, salud de las trazas (Collector arriba, exportaciones con error) | `service`, `method` |
| `ticketera-kubernetes` | CPU y memoria por pod con su límite, reinicios en la última hora, pods listos, último OOMKilled | `namespace`, `service` |
| `ticketera-negocio` | Órdenes por minuto, pagos aprobados y rechazados por minuto, lag de Pagos (total y por partición), reservas por resultado, asientos por evento | |

Las alertas enlazan a `/d/ticketera-servicios?var-service=<servicio>`.

### Recuperar un datasource o un dashboard borrado

Los datasources y dashboards vienen de los ConfigMaps, no de la base de Grafana. Desde la interfaz o la API no se pueden borrar ni editar (`403 Cannot delete read-only data source`). Desaparecen si alguien quita su entrada del ConfigMap (`prune: true`) o borra el ConfigMap; el sidecar recarga Grafana en segundos. Se recuperan aplicando lo que está en Git:

```bash
scripts/datasources.sh estado       # cada UID: si existe y si pasa la prueba de conexión
scripts/datasources.sh restaurar    # kubectl apply de datasources.yaml y espera a que vuelvan los cuatro
kubectl apply -k observabilidad/grafana   # datasources y dashboards juntos
```

`scripts/datasources.sh quitar [UID]` provoca la falla para ensayarla. Cómo se reconoce en Grafana: [diagnóstico guiado](../docs/diagnostico-guiado.md).

## Pruebas

Ensayo del 21/12/2026 en un clúster kind desechable de un nodo, con el emisor `alloy/logs-sinteticos.yaml`, Jaeger 2.20.0 (chart 4.13.1) y el chart de Grafana 15.5.0 (Grafana 13.4.0), que es el que trae el kube-prometheus-stack. El script de instalación de ese día dejó Loki y Alloy listos al primer intento, sin errores ni advertencias en Alloy. Después el script pasó a usar `lib/comun.sh` y a aplicar los ConfigMaps de Grafana; esa versión se prueba en el clúster común.

Etiquetas en Loki (`/loki/api/v1/labels` y `/loki/api/v1/series`), con el nivel todavía en minúsculas:

```
etiquetas: ["app","level","namespace"]
{"app":"logs-sinteticos","level":"error","namespace":"ticketera"}
{"app":"logs-sinteticos","namespace":"ticketera"}          <- texto plano, sin level
{"app":"logs-sinteticos","level":"info","namespace":"ticketera"}
{"app":"logs-sinteticos","level":"warn","namespace":"ticketera"}   <- el emisor escribe "warning"
```

Filtro por traza: `{namespace="ticketera", app="logs-sinteticos"} | json | trace_id="f16e1e0f7f44e86c6398583a0771bfd4"` devolvió las tres líneas de esa traza.

El 23/12 el nivel pasó a mayúsculas, como pide el contrato. El mismo bloque `loki.process` de `config.alloy`, corrido en Docker con Alloy 1.23.0 y Loki 3.6.11 sobre líneas de Spring, Go, Jaeger y texto plano, dejó:

```
level: ["ERROR","INFO","WARN"]
WARN: 2 líneas ("WARN" de Spring y "warning")   ERROR: 2 líneas ("ERROR" y "error")
una serie sin level: la línea de texto plano
```

Grafana, por su API:

| Prueba | Resultado |
|---|---|
| Datasources cargados por el sidecar | `jaeger`, `loki` y `prometheus`, de solo lectura; `prometheus` predeterminado |
| Salud de `loki` y `jaeger` | `OK`. `prometheus` falla en el ensayo porque no había Prometheus |
| Jaeger por Grafana (`/api/services`) | `["logs-sinteticos","jaeger"]` |
| Loki por Grafana con `{app="logs-sinteticos"} \|= "<trace_id>"` | Las líneas de esa traza. El botón traza → logs no se probó ese día: con esa configuración no aparecía, y se corrigió el 23/12 |
| Campo derivado | Guardado como `${__value.raw}` (el `$$` del archivo funciona); la expresión extrae el `trace_id` de una línea real |
| Dashboards | Los tres, con sus UIDs |
| Borrar un datasource o un dashboard por la API | Rechazado: `Cannot delete read-only data source` y `provisioned dashboard cannot be deleted` |
| Borrar el ConfigMap de datasources | Grafana se queda sin los tres datasources |
| `kubectl apply -k observabilidad/grafana` | Los tres datasources vuelven en 2 s, sin reiniciar Grafana |
| Datasource de Jaeger contra Jaeger 2.23.0 y 2.20.0 (23/12, Grafana 13.4.0 en Docker) | 2.23.0: `request failed: 404 Not Found`. 2.20.0: `Data source is working` |

Consultas de los dashboards (23/12): las 26 consultas PromQL se evaluaron contra un Prometheus que leía a Inventario en Docker (`servicios/inventario/prueba-local.sh`) con `honor_labels`, como el ServiceMonitor; la etiqueta `service` la pone Inventario. Todas son válidas. Las de servicios, reservas y asientos devuelven datos; las de Kubernetes, Órdenes, Pagos y Kafka quedan vacías hasta tener kube-state-metrics y los otros servicios, y el panel del Collector marca 0 porque no había Collector. Con la mitad de las reservas sobre asientos ocupados, el panel de errores marcó 50 %: según el contrato, `FAILED_PRECONDITION` también es error.

Ensayo del 23/12/2026 en el clúster `ticketera-p6` levantado con `scripts/levantar.sh`, con un kube-prometheus-stack 96.9.3 provisional (los values, ServiceMonitors y la regla de p95 del integrante 1 aún no estaban) y tráfico de 1 reserva/s a Inventario. Detalle y capturas: [evidencia del diagnóstico guiado](../docs/evidencias/diagnostico-guiado-20261223.md).

| Prueba | Resultado |
|---|---|
| Los cuatro datasources en el clúster (`scripts/datasources.sh estado`) | `OK`, con Jaeger 2.20.0 |
| Log → traza | El campo derivado muestra "Ver traza en Jaeger" en el log `WARN` de Inventario |
| Traza → logs | Con `tags: service.name → app` el span no tenía botón de logs; con la consulta propia aparece "Related logs" y abre los dos logs de la traza |
| Quitar `loki` del ConfigMap | Desaparece en menos de 20 s; los paneles de logs quedan sin datos y la traza pierde "Related logs" |
| Borrar el ConfigMap entero | Desaparecen los cuatro |
| URL de Loki equivocada en el ConfigMap | El datasource existe, pero su prueba falla con `i/o timeout` |
| `scripts/datasources.sh restaurar` | Los cuatro vuelven en 2 a 3 s en los tres casos |
