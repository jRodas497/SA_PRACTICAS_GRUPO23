# Recolector de CPU, memoria e imagen

`scripts/benchmark.sh` usa `collect.sh` si existe y es ejecutable; si no, su respaldo `scripts/lib/stats_fallback.sh`
(`docker stats`). Ambos escriben `stats.csv` con las columnas que lee `scripts/summarize.py`.

| Archivo | Qué hace |
|---|---|
| `collect.sh` | Interfaz del orquestador: `start <dir_corrida> <servicio> <generador>` y `stop <dir_corrida>` |
| `collect.py` | Muestrea por la API de Docker (la misma fuente de `docker stats`) una vez por segundo y contenedor |
| `resumen.py` | Al detener: `resources.json` por fase e `image.json` con el tamaño de la imagen del servicio |

Solo usa Python 3 (biblioteca estándar) y el socket de Docker (`/var/run/docker.sock` o `DOCKER_HOST=unix://...`).

## Uso

Desde el orquestador no hay nada que hacer: `make pilot` y `make benchmark` lo llaman en cada corrida. A mano:

```bash
benchmarks/metrics/collect.sh start /tmp/prueba ticketera-go ticketera-loadgen
# ... carga ...
benchmarks/metrics/collect.sh stop /tmp/prueba
cat /tmp/prueba/resources.json /tmp/prueba/image.json
```

Sin `phases.csv` ni `measure.start`/`measure.end` en el directorio, `resources.json` queda sin ventanas
(solo hay muestras); el orquestador y los scripts de ghz y k6 escriben esas marcas.

## Salidas por corrida

| Archivo | Contenido |
|---|---|
| `stats.csv` | Una fila por contenedor y segundo: servicio, generador (`ticketera-loadgen`) y k6 (`ticketera-k6`) |
| `resources.json` | Por contenedor y fase (`reposo`, `calentamiento`, `medicion`): muestras, CPU % y memoria MiB (media, mediana, máximo), hueco máximo entre muestras y periodos frenados por el límite de CPU |
| `image.json` | Imagen exacta del contenedor (etiqueta e id) y su tamaño sin comprimir en bytes y MiB |
| `collector.env` | Herramienta usada (API o respaldo), contenedores, `RUN`, inicio y fin |
| `collector.log` | Contenedores seguidos y cualquier error del muestreo |

### Columnas de `stats.csv`

| Columna | Unidad | Significado |
|---|---|---|
| `epoch_s` | s (epoch, reloj del anfitrión) | Momento de la lectura del daemon de Docker |
| `contenedor` | | Nombre del contenedor |
| `cpu_pct` | % de un núcleo | CPU del intervalo `(previo_s, epoch_s]`; 100 = 1 vCPU |
| `mem_usada` | MiB (texto, como `docker stats`) | Memoria sin la caché de archivos inactiva |
| `mem_limite` | MiB | Límite de memoria del contenedor |
| `run` | | Corrida (`<lenguaje>/<rpc>/<escenario>/run-<n>`) |
| `previo_s` | s | Lectura anterior: la fila describe el intervalo entre `previo_s` y `epoch_s` |
| `cpu_ns` | ns | CPU acumulada del contenedor |
| `mem_bytes`, `mem_limite_bytes` | bytes | Lo mismo que `mem_usada` y `mem_limite`, sin redondeo |
| `periodos`, `periodos_limitados`, `limitado_ns` | contadores acumulados | Periodos de 100 ms con actividad, periodos en que el kernel frenó al contenedor por agotar su cuota y tiempo frenado |
| `pids` | | Procesos o hilos del contenedor |

Las cinco primeras son las del respaldo, así que `summarize.py` funciona igual con cualquiera de los dos.

## Cálculos y unidades

- **CPU.** La fórmula de `docker stats`: `Δcpu_contenedor / Δcpu_sistema × núcleos × 100`, entre dos lecturas
  consecutivas del daemon (~1 s). **100 % = un núcleo completo**.
- **Cómo se aplica el límite de 1 vCPU.** `cpus: 1.0` se convierte en `NanoCpus=1000000000` y el kernel lo
  guarda en el cgroup del contenedor como `cpu.max = 100000 100000`: 100 ms de CPU por cada periodo de 100 ms.
  Los hilos pueden correr en varios núcleos a la vez, pero si gastan la cuota antes de que termine el periodo,
  el kernel los frena hasta el siguiente. Por eso el servicio no pasa de ~100 %, y `resources.json` informa
  `limitado_pct` = periodos frenados / periodos con actividad en cada fase.
- **Memoria.** `usage − inactive_file` del cgroup (cgroups v2), lo mismo que muestra `docker stats`. MiB = 2²⁰ bytes.
  El límite es `memory.max` = 512 MiB, sin swap (`memory.swap.max = 0`).
- **Intervalo.** El daemon entrega una lectura por segundo y contenedor. El respaldo con `docker stats`
  escribe cada 0.5 s, pero los datos cambian cada 1 s: la mitad de sus filas repite la anterior.
- **Muestras perdidas.** Un contenedor se empieza a seguir hasta 0.25 s después de que arranca y la primera
  lectura se descarta, porque no tiene intervalo previo. `hueco_max_s` muestra si faltaron lecturas. Si el
  muestreo falla, se registra en `collector.log` y no se inventan filas.

## Ventanas por fase (`resources.json`)

| Fase | Inicio | Fin |
|---|---|---|
| `reposo` | `idle_start` de `phases.csv` | `idle_end` |
| `calentamiento` | `warmup.start` | `warmup.end`; con ghz, como mucho `warmup.start + WARMUP_S` |
| `medicion` | `measure.start` | `measure.end`; con ghz, como mucho `measure.start + DURATION_S` |

ghz escribe `<fase>.end` después de guardar su JSON, que en una corrida oficial tarda varios segundos con
el servicio ya sin carga; por eso su ventana se recorta a la duración declarada en `ghz-params.env`. k6
escribe `measure.end` apenas termina. Una muestra entra en la fase solo si su intervalo completo
`(previo_s, epoch_s]` queda dentro; así el calentamiento no se mezcla con la medición.

## Tamaño de imagen (`image.json`)

Definición: **tamaño sin comprimir de las capas de la etiqueta exacta** del contenedor medido, en bytes y en
MiB. No es el tamaño del builder ni el comprimido del registro.

`docker image inspect -f '{{.Size}}'` no sirve como definición uniforme. Con el almacén de imágenes de
containerd (Docker Engine 29 en Fedora, `driver-type io.containerd.snapshotter.v1`) devuelve el uso en disco:
lo comprimido más lo descomprimido. Con `overlay2` devuelve solo lo descomprimido. `resumen.py` toma
`ImageData.Size.Unpacked` de la API (`GET /images/json?manifests=1`) y, con `overlay2`, `Size`.

| Imagen (go, 9/12) | Bytes | MiB |
|---|---:|---:|
| Comprimida (registro, `CONTENT SIZE`) | 5 101 523 | 4.9 |
| **Sin comprimir (la que se reporta)** | **17 297 408** | **16.5** |
| `docker image inspect .Size` con containerd (`DISK USAGE`) | 22 398 931 | 21.4 |

## Tiempo de arranque

Lo mide `scripts/benchmark.sh` (una sola fuente): reloj monotónico (`/proc/uptime`), desde justo antes de
`docker start` hasta la primera respuesta `SERVING` de `healthprobe`, con un intento cada 0.1 s y timeout de
120 s; no incluye build ni pull. Este recolector no lo duplica.

Resolución medida (9/12, 3 repeticiones por lenguaje, segundos desde `docker start`):

| Lenguaje | Sonda actual (`-timeout 1s`) | Sonda con `-timeout 100ms` | Sondeo continuo cada 10 ms | Log del servicio − `StartedAt` |
|---|---:|---:|---:|---:|
| go | 0.19-0.20 | 0.19-0.20 | 0.15-0.22 | 0.12 |
| rust | 0.19 | 0.19 | 0.15 | (su log no tiene hora) |
| dotnet | **1.40** | 0.49-0.51 | 0.41 | (no escribe log al arrancar) |
| java | 2.62-2.66 | 2.68-2.75 | 2.60-2.71 | 2.31-2.40 |

`healthprobe` usa `WaitForReady` con su timeout: si un intento llega antes de que el servidor escuche,
gRPC espera el *backoff* de reconexión (~1 s) y el intento dura el timeout completo. Con .NET eso suma
~1 s al arranque medido. Con `-timeout 100ms` en `probe_serving` (`scripts/benchmark.sh`), el resultado
coincide con el sondeo continuo. Go y Rust quedan cerca de la resolución del método (~50 ms de `docker exec`
más el intervalo de sondeo).

## Comprobación (piloto, 9/12, no oficial)

`scripts/benchmark.sh --mode pilot` con go/obtener/constant (ghz) y java/obtener/flash (k6), en una copia
del repositorio:

- `stats.csv`: una fila por contenedor cada 1.004 s (mediana), sin filas repetidas; `ticketera-k6` se siguió
  en el calentamiento y en la medición. `summarize.py` lo procesó sin cambios.
- `resources.json`, java flash: CPU media 98.1 % en calentamiento y 97.6 % en medición, con 88 % de los
  periodos frenados por el límite; 0.07 % en reposo. k6: 308 % de sus 400 % en la medición.
- go constant: el **generador quedó saturado** (ghz 395 % de 400 %, 100 % de periodos frenados) con el
  servicio al 75 %: con 4 CPU, ghz no alcanza a saturar a Go. `summarize.py` también lo marcó.
- `image.json`: go 16.5 MiB y java 214.5 MiB sin comprimir (`docker image inspect .Size`: 22.4 y 312.8 MB).
