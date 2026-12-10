# Resultados: crudos, procesados y gráficas

| Carpeta | Contenido | Quién lo escribe |
|---|---|---|
| `raw/<lenguaje>/<rpc>/<escenario>/run-<n>/` | Crudos de cada corrida oficial (ver `docs/metodologia.md` §5). No se editan | `scripts/benchmark.sh` |
| `processed/` | `corridas.csv`, `agregado.csv`, `tramos.csv`, `condiciones.json`, `tablas.md` | `scripts/procesar.py` |
| `processed/` | `runs.csv`, `summary.csv` | `scripts/summarize.py` |
| `charts/` | Una gráfica SVG por métrica | `scripts/graficas.py` |
| `pilot/` | Lo mismo para las corridas de humo. Git lo ignora y no va al reporte | los mismos scripts |

## Crudos de ghz comprimidos

`ghz.json` y `warmup.json` se guardan como `.json.gz` (gzip, sin pérdida): sin comprimir rondan 90 MB cada uno y GitHub rechaza archivos de más de 100 MB. Los scripts leen ambas formas. Para ver uno: `zcat ghz.json.gz | less`.

## Regenerar

Solo hace falta Python 3; los scripts usan únicamente la biblioteca estándar. Leen los crudos sin modificarlos y son deterministas: los mismos crudos producen los mismos archivos.

```bash
python3 scripts/procesar.py     # results/raw       -> results/processed
python3 scripts/graficas.py     # results/processed -> results/charts

# piloto
python3 scripts/procesar.py --raiz results/pilot/raw --salida results/pilot/processed
python3 scripts/graficas.py --entrada results/pilot/processed --salida results/pilot/charts
```

`procesar.py` resume en consola las corridas no válidas, lo que falta, los grupos con menos de 3 corridas y dónde se saturó el generador.

## Corridas válidas y faltantes

- **Válida:** estado `OK` y crudo de carga legible (`ghz.json.gz` o `k6-summary.json`).
- **No válida:** las demás. Quedan en `corridas.csv` con `valida=no` y su `motivo` (estado `FAILED` o `SKIPPED`, manifiesto ilegible, JSON truncado), y también se listan en `tablas.md`.
- **Reintento:** si una repetición tiene dos intentos válidos (`run-<n>` y `run-<n>-retry-<k>`), se usa el último. El otro queda como "reemplazada".
- **Faltantes:** si falta `resources.json` o `image.json`, la corrida sigue valiendo para latencia y throughput. Sus recursos quedan vacíos y la columna `faltantes` lo dice. Nada se imputa.

## Definiciones

| Columna | Definición | Fuente |
|---|---|---|
| `p50_ms`, `p95_ms`, `p99_ms` | Percentiles de latencia de todas las solicitudes de la ventana de medición | `ghz.json.gz` (`latencyDistribution`), `k6-summary.json` (`latencia_ms`) |
| `rps_total` | Solicitudes terminadas / duración real de la medición | ghz: `count / total`; k6: `solicitudes / duracion_real_s` |
| `rps_ok` | Solicitudes con estado OK / duración real (throughput exitoso) | ídem |
| `tasa_errores_pct` | (denominador − OK) / denominador × 100. Denominador: solicitudes terminadas (ghz) o intentos, que incluyen los fallos de conexión (k6) | ídem |
| `errores_fin_ventana` | Solicitudes que ghz corta al vencer `-z` (`use of closed network connection`, `Canceled`). Entran en la tasa de errores, pero se cuentan aparte y se avisan, porque no son fallas del servicio | `ghz.json.gz` (`errorDistribution`, `endReason=timeout`) |
| `carga_cpu_pct`, `carga_mem_mib` | Media de las muestras del servicio en la ventana de medición. CPU: 100 = 1 vCPU. Memoria: uso − caché inactiva, como `docker stats` | `resources.json` (T17) |
| `carga_mem_max_mib` | Máximo de esas muestras | ídem |
| `reposo_cpu_pct`, `reposo_mem_mib` | Media en la ventana de reposo, tras `SERVING` y antes del calentamiento | ídem |
| `carga_cpu_limitado_pct` | % de periodos de CPU en que el kernel frenó al servicio por su límite | ídem |
| `generador_cpu_pct` | Media del generador en la medición: `ticketera-loadgen` (ghz) o `ticketera-k6` | ídem |
| `generador_saturado` | ghz: media ≥ 90 % de su límite. k6: el quinto de muestras más alto ≥ 90 % (`k6-generador.json`) | ídem |
| `arranque_s` | De `docker start` a la primera sonda `SERVING` | `manifest.json` |
| `imagen_mib` | Capas sin comprimir de la etiqueta exacta | `image.json` (T17) |

Avisos por corrida (`avisos`):

- generador saturado;
- servicio al límite de CPU (≥ 90 % de 1 vCPU);
- memoria a ≥ 90 % de 512 MiB;
- hueco de más de 2.5 s entre muestras;
- errores de fin de ventana;
- k6 sin alcanzar los VUs objetivo.

## Agregación

- **Por grupo.** `agregado.csv` tiene una fila por lenguaje × RPC × escenario × métrica, con n, mediana, mínimo, máximo y el valor de cada corrida (`por_corrida`). La mediana de los p95 de 3 corridas **no** es el p95 de todas las solicitudes juntas.
- **Por lenguaje.** Arranque, reposo e imagen se miden antes de la carga y no dependen del RPC ni del escenario. Se agregan por lenguaje con todas sus corridas válidas (`rpc=todos`, hasta n = 12).
- **Sin comparaciones cruzadas.** No se comparan RPC ni escenarios entre sí: cada combinación tiene su tabla y su panel, con escala propia.
- **Tramos de la venta flash.** `tramos.csv` guarda la latencia por tramo de VUs (1-100, 101-200, …) de cada corrida. La gráfica usa la mediana entre corridas.

## Gráficas (`charts/`)

| Archivo | Muestra |
|---|---|
| `latencia.svg` | p50, p95 y p99 por lenguaje; un panel por RPC × escenario |
| `rps.svg` | Throughput exitoso |
| `errores.svg` | Tasa de errores |
| `cpu_carga.svg` | CPU media bajo carga, con la línea del límite de 1 vCPU |
| `memoria_carga.svg` | Memoria máxima bajo carga |
| `reposo.svg` | CPU y memoria en reposo |
| `arranque.svg` | Tiempo hasta `SERVING` |
| `imagen.svg` | Tamaño de imagen sin comprimir |
| `flash_tramos.svg` | Venta flash: p95 según los VUs activos, una línea por lenguaje |

Cómo leerlas:

- **Barras.** La barra es la mediana de las corridas válidas y la línea vertical va del mínimo al máximo. Bajo cada lenguaje se indica `n`.
- **Avisos en la gráfica.** Bajo cada panel, `▲ gen. saturado: Go 3/3, …` lista los lenguajes en que el generador se saturó en k de n corridas: esas cifras miden en parte al generador. El título dice `PILOTO, no oficial` si alguna corrida no es del modo oficial (`mode` del manifiesto).
- **Archivo.** El SVG es texto: a la vez la imagen y su fuente editable. GitHub lo muestra en el Markdown. Al abrirlo en el navegador, cada barra o punto muestra al pasar el puntero su mediana, su rango y el valor de cada corrida. Trae modo claro y oscuro.
- **Colores.** Una sola serie va en azul. p50, p95 y p99 van en una rampa de un solo tono, de claro a oscuro. En `flash_tramos.svg` cada lenguaje tiene un color fijo (Go azul, Rust naranja, .NET verde agua, Java amarillo) y su nombre al final de la línea. Se comprobaron la separación para daltonismo y el contraste en los dos modos.
- **Valores exactos.** Todas las cifras de las gráficas están en `processed/tablas.md`.
