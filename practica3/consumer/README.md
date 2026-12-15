# Consumidor de pagos (Go)

Lee `OrdenCreada` de `ordenes.creadas` en el consumer group `pagos`, cobra cada orden **una sola vez** con
una pasarela simulada y publica `PagoProcesado` en `pagos.procesados`. Lo que no se puede procesar va a
`ordenes.dlq` como `OrdenDLQ`. El flujo completo, los estados y la recuperación están en
[`docs/consumidor-idempotente.md`](../docs/consumidor-idempotente.md); las decisiones, en
[`docs/decisiones.md`](../docs/decisiones.md).

![Diagrama de secuencia del consumidor de pagos](../docs/diagramas/secuencia-consumidor.png)

Fuente editable: [`docs/diagramas/secuencia-consumidor.drawio`](../docs/diagramas/secuencia-consumidor.drawio).

Resumen de garantías:

- `enable.auto.commit=false`: el offset se confirma a mano, por partición, solo después de que el resultado
  quedó publicado con `acks=all` (o el mensaje quedó en la DLQ con ACK).
- Redis `SET pagos:idempotency:<idempotencyKey> EN_PROCESO NX EX 86400` reserva la clave; un lease corto
  (`pagos:lease:<clave>`, con token y comparación atómica) protege el procesamiento en curso.
- El registro de cobros (bbolt en el volumen `pagos-ledger`) es la prueba durable: una orden tiene a lo
  sumo un cobro, y el cobro y su registro son la misma transacción. Si Redis pierde la clave, el registro
  impide el segundo cobro.
- Lee con el esquema lector `OrdenCreada` v1 y resuelve el esquema escritor por el id de la cabecera; un
  evento escrito con v2 se lee sin `metodoPago`.

## Estructura

| Paquete | Qué hace |
|---|---|
| `cmd/consumidor` | Arranque: configuración, registro de cobros, Registry, Redis, Kafka y servidor de salud |
| `cmd/cobros` | Herramienta de consulta del registro de cobros (JSON); corre dentro del pod |
| `internal/config` | Variables de entorno y validación (informa todas las fallas juntas) |
| `internal/eventos` | Structs Avro, validación de la orden, `ordenId` determinista y huella de los datos |
| `internal/registro` | Cliente mínimo de la API ccompat de Apicurio (solo lectura) |
| `internal/codec` | Formato del cable (0x00 + id de 4 bytes + Avro), resolución escritor → lector v1 |
| `internal/idempotencia` | Reserva de la clave y lease en Redis (SET NX y scripts Lua) |
| `internal/ledger` | Registro durable de cobros (bbolt): cobros, índice de claves, fallas, failpoints |
| `internal/pasarela` | Pasarela simulada (aprobado, rechazado, fallas programadas) |
| `internal/procesador` | Decide qué hacer con cada mensaje: reservar, cobrar, publicar, DLQ, commit |
| `internal/consumidor` | Bucle de Kafka con franz-go: poll, procesamiento secuencial por partición, commit manual |
| `internal/salud` | `/salud/vivo`, `/salud/listo`, `/estado` y consultas `/cobros` |

## Construir y probar

Requiere Go 1.26 o posterior. Compilar las dependencias necesita del orden de 1,5 GB de memoria libre.

```bash
cd practica3/consumer
go vet ./...
go test ./...        # las pruebas leen ../schemas (fixtures y .avsc); no necesitan Kafka ni Redis
```

Las pruebas de `internal/procesador` recorren los escenarios de caída, duplicados y DLQ con el codec y el
registro de cobros reales, y Redis, Kafka y el Registry simulados en memoria. La misma prueba contra el
clúster es `scripts/test-duplicates.sh`.

Imagen (desde `practica3/`, porque copia los `.avsc` de `schemas/`, que siguen siendo la única fuente):

```bash
docker build -f consumer/Dockerfile -t ticketera/consumidor-pagos:dev .
```

Para cargarla en kind, ver la sección 8 de [`docs/config-p3.md`](../docs/config-p3.md).

## Configuración

Solo por variables de entorno. Las comunes son las de `docs/config-p3.md`, sección 4:

| Variable | Por defecto | Uso |
|---|---|---|
| `KAFKA_BOOTSTRAP_SERVERS` | obligatoria | `ticketera-kafka-bootstrap:9092` |
| `SCHEMA_REGISTRY_URL` | obligatoria | `http://apicurio-registry:8080/apis/ccompat/v7` |
| `REDIS_ADDR` | obligatoria | `redis:6379` |
| `KAFKA_GROUP_ID` | `pagos` | Consumer group |
| `TOPICO_ORDENES_CREADAS` | `ordenes.creadas` | Entrada |
| `TOPICO_PAGOS_PROCESADOS` | `pagos.procesados` | Salida; subject `pagos.procesados-value` |
| `TOPICO_ORDENES_DLQ` | `ordenes.dlq` | DLQ; subject `ordenes.dlq-value` |
| `PAYMENT_LEDGER_PATH` | `/data/ledger.db` | Archivo del registro de cobros (volumen `pagos-ledger`) |
| `HEALTH_PORT` | `8081` | Salud y consultas HTTP |

Propias del consumidor:

| Variable | Por defecto | Uso |
|---|---|---|
| `ESQUEMAS_DIR` | `/app/schemas` | Carpeta con `OrdenCreada-v1.avsc`, `PagoProcesado.avsc` y `OrdenDLQ.avsc` (copiados de `schemas/` en la imagen) |
| `LEASE_PROCESAMIENTO` | `30s` (mínimo `5s`) | Duración del lease de procesamiento en Redis. Tras una caída, el mensaje se retoma cuando vence |
| `COBRO_MONTO_MAXIMO` | `10000000` | Monto (en centavos) por encima del cual la pasarela simulada rechaza |
| `COBRO_PREFIJO_FALLA` | `falla-cobro-` | Claves con este prefijo fallan en el cobro; `ninguno` desactiva la regla |
| `COBRO_DEMORA` | `0` | Espera de cada cobro (duración de Go), para observar un reinicio a mitad |
| `COBRO_PAUSA_REINTENTO` | `1s` | Tras la falla n del cobro se espera n × este valor |
| `PAGOS_FAILPOINT` | vacío | Failpoint de laboratorio: `antes-de-cobro`, `despues-de-cobro` o `antes-de-commit` |
| `PAGOS_FAILPOINT_CLAVE` | vacío | idempotencyKey a la que aplica el failpoint (obligatoria con `PAGOS_FAILPOINT`) |

Ninguna variable lleva secretos. Códigos de salida: 0 al detenerse con SIGTERM o SIGINT, 1 si algo falla,
2 si la configuración no es válida. Mientras el Registry, Redis o el registro de cobros no están disponibles
al arrancar, el consumidor reintenta y `/salud/listo` responde 503.

## Pasarela simulada

No mueve dinero ni recibe datos de tarjeta. Reglas fijas, en este orden:

1. `idempotencyKey` que empieza con `COBRO_PREFIJO_FALLA`: falla técnica. Si después del prefijo viene un
   dígito n (1 a 9), falla solo los primeros n intentos (`falla-cobro-2-x` aprueba al tercero); si no, falla
   siempre y, al tercer intento, la orden va a la DLQ como `COBRO_FALLIDO`.
2. Monto mayor que `COBRO_MONTO_MAXIMO`: `RECHAZADO`, con motivo. Es un resultado de negocio: se publica
   como `PagoProcesado` y no se reintenta.
3. En cualquier otro caso: `APROBADO`.

## Failpoints de laboratorio

Deshabilitados por defecto. Con `PAGOS_FAILPOINT=<punto>` y `PAGOS_FAILPOINT_CLAVE=<clave>`, la primera vez
que el procesamiento de esa clave llega al punto, el consumidor lo anota en el registro de cobros, escribe
`FAILPOINT alcanzado` en el log y se queda detenido **sin confirmar el offset** hasta que el pod termina.
Se activa una sola vez por clave y punto, aunque el pod se reinicie con la misma configuración.

| Punto | Estado al detenerse |
|---|---|
| `antes-de-cobro` | Clave reservada en Redis (`EN_PROCESO`) y lease tomado; sin cobro |
| `despues-de-cobro` | Cobro en el registro (`publicado = false`); sin `PagoProcesado` ni commit |
| `antes-de-commit` | `PagoProcesado` confirmado por Kafka y Redis `COMPLETADO`; sin commit |

`scripts/test-duplicates.sh` los arma, publica 100 duplicados, mata el pod y comprueba el resultado. Solo
deben usarse en el namespace de laboratorio.

## HTTP (puerto 8081)

| Ruta | Respuesta |
|---|---|
| `GET /salud/vivo` | 200 mientras el proceso responde (livenessProbe) |
| `GET /salud/listo` | 200 cuando terminó de arrancar, 503 antes (startupProbe y readinessProbe) |
| `GET /estado` | Contadores, particiones asignadas, último error y failpoint |
| `GET /cobros/resumen` | Totales del registro de cobros |
| `GET /cobros/orden?clave=K` u `?ordenId=O` | Cobro, fallas, failpoints y número de cobros de la orden |
| `GET /cobros?limite=N` | Últimos N cobros |

## Herramienta `cobros`

El consumidor tiene abierto el archivo del registro (bbolt no admite un segundo proceso), así que la
herramienta le pregunta por HTTP desde dentro del pod:

```bash
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros resumen
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros orden --clave <idempotencyKey>
kubectl --context kind-ticketera-p3 -n ticketera-p3 exec deploy/consumidor-pagos -- /app/cobros listar --limite 10
```

Con `--ledger /data/ledger.db` abre el archivo en modo lectura; sirve solo con el consumidor detenido.
Salida JSON; códigos 0 (respondió), 1 (no pudo consultar), 2 (uso inválido).

## Contrato de despliegue

El manifiesto `infra/apps/` del consumidor lo escribe la infraestructura (I1). El consumidor necesita:

- Una sola réplica y estrategia `Recreate`: el registro de cobros admite un solo escritor. Si por error
  arrancan dos pods, el segundo espera en el arranque (bloqueo del archivo) y no procesa.
- El PVC `pagos-ledger` montado en `/data`, escribible por el uid/gid 65532 (`fsGroup: 65532`).
  Se sugiere `ReadWriteOncePod` si la StorageClass lo admite.
- Probes HTTP en el puerto 8081. El arranque espera al Registry y a Redis, así que la startupProbe necesita
  margen.
- Que la instalación registre `PagoProcesado` en `pagos.procesados-value` y `OrdenDLQ` en
  `ordenes.dlq-value`: el consumidor solo busca sus ids, no registra esquemas.

Manifiesto sugerido:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: consumidor-pagos
  labels:
    app.kubernetes.io/name: consumidor-pagos
    app.kubernetes.io/part-of: ticketera-p3
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app.kubernetes.io/name: consumidor-pagos
  template:
    metadata:
      labels:
        app.kubernetes.io/name: consumidor-pagos
        app.kubernetes.io/part-of: ticketera-p3
    spec:
      terminationGracePeriodSeconds: 30
      securityContext:
        runAsNonRoot: true
        runAsUser: 65532
        runAsGroup: 65532
        fsGroup: 65532
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: consumidor
          image: ticketera/consumidor-pagos:dev
          imagePullPolicy: IfNotPresent
          env:
            - {name: KAFKA_BOOTSTRAP_SERVERS, value: "ticketera-kafka-bootstrap:9092"}
            - {name: SCHEMA_REGISTRY_URL, value: "http://apicurio-registry:8080/apis/ccompat/v7"}
            - {name: REDIS_ADDR, value: "redis:6379"}
            - {name: KAFKA_GROUP_ID, value: "pagos"}
            - {name: TOPICO_ORDENES_CREADAS, value: "ordenes.creadas"}
            - {name: TOPICO_PAGOS_PROCESADOS, value: "pagos.procesados"}
            - {name: TOPICO_ORDENES_DLQ, value: "ordenes.dlq"}
            - {name: PAYMENT_LEDGER_PATH, value: "/data/ledger.db"}
            - {name: HEALTH_PORT, value: "8081"}
          ports:
            - {name: salud, containerPort: 8081}
          startupProbe:
            httpGet: {path: /salud/listo, port: salud}
            periodSeconds: 2
            failureThreshold: 90
          readinessProbe:
            httpGet: {path: /salud/listo, port: salud}
            periodSeconds: 5
          livenessProbe:
            httpGet: {path: /salud/vivo, port: salud}
            periodSeconds: 10
            failureThreshold: 3
          resources:
            requests: {cpu: 50m, memory: 64Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          volumeMounts:
            - {name: ledger, mountPath: /data}
      volumes:
        - name: ledger
          persistentVolumeClaim:
            claimName: pagos-ledger
```
