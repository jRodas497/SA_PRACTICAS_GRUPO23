# Reporte técnico: el servicio de eventos en Go, Rust, .NET y Java

> **Estado: borrador previo a la corrida oficial.** Metodología, factores de cada runtime y criterios de recomendación se escribieron antes de medir. Las secciones marcadas **Pendiente** se completan con la corrida oficial del jueves 10/12/2026 (`results/raw`). Ninguna cifra de este reporte sale de otra fuente.

## Índice

1. [Introducción](#1-introducción)
2. [Metodología](#2-metodología)
3. [Resultados](#3-resultados)
4. [Análisis por runtime](#4-análisis-por-runtime)
5. [Recomendación para Inventario](#5-recomendación-para-inventario)
6. [Limitaciones y trabajo futuro](#6-limitaciones-y-trabajo-futuro)
7. [Conclusiones](#7-conclusiones)
8. [Anexo: archivos de datos y fuentes](#8-anexo-archivos-de-datos-y-fuentes)

## 1. Introducción

La ticketera debe responder en milisegundos cuando miles de personas consultan el mismo evento a la vez. El lenguaje y la imagen de cada servicio son decisiones de arquitectura, y este reporte las toma con datos propios.

Se implementó el mismo servicio gRPC de consulta de eventos en Go, Rust, .NET 8 y Spring Boot (Java). Cada implementación se empaquetó en un contenedor limitado a 1 vCPU y 512 MiB y se midió con dos escenarios de carga: una carga constante con ghz y una venta flash con k6. Se comparan latencia (p50, p95, p99), throughput, errores, CPU y memoria en reposo y bajo carga, tiempo de arranque y tamaño de imagen. Al final se recomienda un lenguaje para el servicio de Inventario.

## 2. Metodología

Los detalles operativos están en [metodologia.md](metodologia.md). Las definiciones exactas de cada métrica, en [results/README.md](../results/README.md).

### 2.1 Servicio medido

- **Contrato único:** [proto/evento.proto](../proto/evento.proto), servicio `ticketera.v1.EventoService` con `ObtenerEvento` (un evento por ID) y `ListarEventos` (los primeros 50, en orden). Detalle en [contrato.md](contrato.md).
- **Mismos datos:** `data/eventos.json`, 1 000 eventos. Su SHA-256 se verifica antes de cada batería.
- **Misma lógica:** los datos se cargan al arrancar en un índice por ID y una lista ordenada. Cada solicitud arma un mensaje nuevo, sin cachés de respuestas ni logs por solicitud. La salud (`grpc.health.v1.Health`) pasa a `SERVING` al terminar la carga.
- **Equivalencia comprobada:** `tests/equivalencia/probar.sh` (12 casos) y `postman/flujo.sh` (10 casos) pasan en los cuatro. Las diferencias conocidas son textos de error y la salud de servicios desconocidos, y están fuera del camino medido (README de cada servicio).

### 2.2 Entorno

- Una sola máquina con Docker Compose. **Pendiente:** CPU, núcleos, RAM, kernel y versión de Docker, copiados de `results/processed/condiciones.json`, y confirmar que los demás contenedores estaban detenidos.
- **Límites del servicio:** `cpus: 1.0`, `mem_limit: 512m` y `memswap_limit: 512m`, sin swap. El orquestador aborta la corrida si `docker inspect` no muestra esos valores, y los guarda en `manifest.json`.
- **Un servicio a la vez.** El generador corre en otro contenedor de la misma máquina y red, con su propio límite de CPU (`LOADGEN_CPUS`; valor oficial **pendiente**, ver 2.6).

### 2.3 Versiones

| Implementación | Compilador o runtime | Bibliotecas gRPC | Imagen final (usuario) |
|---|---|---|---|
| Go | Go 1.26.11 | grpc-go 1.80.0 | `distroless/static-debian13:nonroot` (65532) |
| Rust | Rust 1.96.0 | tonic 0.14.9, tokio 1.54.1 | `distroless/cc-debian13:nonroot` (65532) |
| .NET | SDK 8.0.404, ASP.NET Core 8.0.11 | Grpc.AspNetCore 2.67.0 | `aspnet:8.0.11-jammy-chiseled` (1654) |
| Java | Temurin 21.0.10 | Spring Boot 4.2.0, spring-grpc 1.1.2, grpc-java 1.84.1 | `distroless/java21-debian12:nonroot` (65532) |

| Herramienta | Versión |
|---|---|
| ghz | v0.120.0, en `ticketera/loadgen:1.0.0` |
| k6 | 2.4.0 (`grafana/k6:2.4.0`, fijada por digest) |
| Recolector y procesamiento | Python 3, solo biblioteca estándar |

Las imágenes base van fijadas por digest o versión exacta; ninguna usa `latest`. Configuración de runtime que influye en las mediciones:

| Implementación | Configuración | Fuente |
|---|---|---|
| Go | Con 1 vCPU, `GOMAXPROCS` vale 2 (valor por defecto) | [services/go/README.md](../services/go/README.md) |
| Rust | Tokio usa 1 hilo de trabajo (valor por defecto) | [services/rust/README.md](../services/rust/README.md) |
| .NET | `DOTNET_gcServer=0` (GC de estación de trabajo), `DOTNET_TieredPGO=1` | `services/dotnet/Dockerfile`, [metodologia.md §8](metodologia.md) |
| Java | `-XX:+UseSerialGC -XX:MaxRAMPercentage=60 -XX:+ExitOnOutOfMemoryError` | [services/java/README.md](../services/java/README.md) |

### 2.4 Escenarios de carga

| | Carga constante | Venta flash |
|---|---|---|
| Herramienta | ghz | k6 con su módulo gRPC |
| Carga | 100 solicitudes concurrentes sobre 10 conexiones, sin límite de RPS | Rampa de 0 a 500 VUs, sin meseta; una conexión por VU y sin pausa |
| Medición | 60 s | 60 s (la rampa) |
| Calentamiento | 30 s aparte, no se mide | 30 s con la misma rampa comprimida, no se mide |
| Timeout por llamada | 5 s | 5 s |

Se miden los dos RPC por separado. `obtener` recorre los 1 000 IDs en orden circular y `listar` envía una solicitud vacía. En total son 4 lenguajes × 2 RPC × 2 escenarios × 3 repeticiones = 48 corridas.

100 solicitudes concurrentes y 500 VUs no son cargas equivalentes ([ADR 0003](adr/0003-dudas-abiertas.md)). Por eso solo se comparan lenguajes dentro del mismo RPC y escenario.

### 2.5 Ciclo de cada corrida

1. Estado limpio y contenedor nuevo: cada repetición arranca en frío.
2. Verificación de límites.
3. Arranque hasta la primera respuesta `SERVING`, con reloj monotónico y sondeo cada 0.1 s, sin build ni pull.
4. Reposo de 15 s.
5. Calentamiento.
6. Medición.
7. Se guardan los crudos y `manifest.json`.

Una corrida fallida se conserva con su motivo, y el reintento crea `run-N-retry-K`. La CPU y la memoria se muestrean cada segundo por la API de Docker y se separan por fase (reposo, calentamiento y medición) con marcas de tiempo.

### 2.6 Métricas y agregación

| Métrica | Origen | Qué representa |
|---|---|---|
| p50, p95, p99 | `ghz.json`, `k6-summary.json` | Latencia de las solicitudes de la ventana de medición |
| RPS exitoso y total | ídem | Solicitudes OK, y todas las terminadas, entre la duración de la medición |
| Tasa de errores | ídem | (denominador − OK) / denominador, por código gRPC |
| CPU y memoria | `resources.json` | Media y máximo por fase; 100 % = 1 vCPU; memoria sin caché inactiva, como `docker stats` |
| Arranque | `manifest.json` | Segundos desde `docker start` hasta `SERVING` |
| Imagen | `image.json` | MiB sin comprimir de la etiqueta exacta |

Cada valor reportado es la **mediana de las 3 corridas válidas, con mínimo y máximo**. La mediana de los p95 de cada corrida no es el p95 de todas las solicitudes juntas.

**Validez:**

- **Generador saturado.** Una corrida se marca si el generador supera el 90 % de su límite de CPU, porque entonces mide al generador. En el piloto (no oficial, 10 s de medición) pasó con 4 CPU en 21 de 48 corridas, todas de Go y Rust. Con 8 CPU no pasó en ninguna de 8 corridas de Go y Rust, y Rust en carga constante subió de ~22 400 a ~39 400 RPS. Se reproduce con `LOADGEN_CPUS=4 make pilot` y `LOADGEN_CPUS=8 make pilot`. **Pendiente:** valor usado en la corrida oficial.
- **Servicio al límite.** Se marca la corrida si la CPU media del servicio llega a ≥ 90 % de 1 vCPU, o si su memoria máxima llega a ≥ 90 % de 512 MiB.
- **Errores de fin de ventana de ghz.** Al vencer `-z`, ghz corta las llamadas en vuelo (como mucho, la concurrencia). Se cuentan aparte y no se restan.

### 2.7 Cómo reproducir

```bash
make build
LOADGEN_CPUS=<valor oficial> make benchmark   # results/raw + results/processed (summarize.py)
python3 scripts/procesar.py                   # results/processed: corridas, agregado, tramos, tablas.md
python3 scripts/graficas.py                   # results/charts: 9 SVG
```

## 3. Resultados

**Pendiente: corrida oficial.** Cada subsección lleva su gráfica y la tabla copiada de `results/processed/tablas.md`, que genera `scripts/procesar.py`; si difieren, vale la generada. En las gráficas, la barra es la mediana y la línea va del mínimo al máximo. Cada panel tiene su propia escala.

### 3.1 Latencia

![Latencia p50, p95 y p99 por lenguaje](../results/charts/latencia.svg)

### 3.2 Throughput y errores

![RPS exitoso por lenguaje](../results/charts/rps.svg)

![Tasa de errores por lenguaje](../results/charts/errores.svg)

### 3.3 CPU y memoria

![CPU del servicio bajo carga](../results/charts/cpu_carga.svg)

![Memoria máxima bajo carga](../results/charts/memoria_carga.svg)

![CPU y memoria en reposo](../results/charts/reposo.svg)

### 3.4 Arranque e imagen

![Tiempo de arranque hasta SERVING](../results/charts/arranque.svg)

![Tamaño de imagen](../results/charts/imagen.svg)

### 3.5 Venta flash: latencia según los VUs activos

![p95 por tramo de VUs](../results/charts/flash_tramos.svg)

## 4. Análisis por runtime

Los factores de esta sección son **hipótesis**. No se midieron pausas de GC ni compilaciones JIT, así que ninguna relación de causa queda comprobada. Cada hipótesis dice qué debería verse en los datos si fuera cierta, y la columna de evidencia se completa con la corrida oficial.

Una señal medida ayuda a contrastarlas: `carga_cpu_limitado_pct` en `corridas.csv`, el porcentaje de periodos de 100 ms en que la cuota de 1 vCPU frenó al contenedor. Con 1 vCPU, el kernel da al contenedor 100 ms de CPU por cada periodo de 100 ms. Si varios hilos la gastan antes de tiempo, el contenedor espera hasta el periodo siguiente, y esa espera aparece en la cola de latencia.

Bases: README de Go y de Rust (integrante 1), [metodologia.md §8](metodologia.md) para .NET (integrante 2) y README de Java (integrante 3).

### 4.1 Go

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| Binario nativo estático | Sin JIT ni carga de runtime: arranque bajo 0.5 s y la imagen más chica | Pendiente |
| GC concurrente, no generacional | Pausas cortas, pero el marcado gasta CPU y cada solicitud asigna memoria: más CPU por solicitud que Rust y un p99 sin saltos grandes | Pendiente |
| `GOMAXPROCS` 2 con cuota de 1 vCPU | Dos hilos gastan la cuota antes de que termine el periodo: `carga_cpu_limitado_pct` alto cuando la CPU se acerca a 100 %, con el p99 subiendo a la par | Pendiente |

### 4.2 Rust

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| Binario nativo, sin GC | La memoria se libera al salir de alcance: la menor memoria y ninguna pausa propia en la cola | Pendiente |
| Tokio con 1 hilo de trabajo | No compite consigo mismo por la cuota: `carga_cpu_limitado_pct` cerca de 0 y la menor CPU por solicitud | Pendiente |
| Imagen `cc` (con libc) | Un poco mayor que la `static` de Go | Pendiente |

### 4.3 .NET

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| JIT escalonado y PGO dinámico | Arranque de 1 a 2 s y primeras solicitudes lentas. Tras 30 s de calentamiento, el código caliente ya está recompilado: throughput estable entre repeticiones | Pendiente |
| GC generacional de estación de trabajo | Pausas cortas de la generación joven en el p99; memoria intermedia entre los nativos y Java | Pendiente |
| Pool de hilos que crece por pasos | En la rampa, si los hilos crecen más lento que los VUs, el p95 salta en algún tramo en vez de crecer parejo | Pendiente |
| Runtime de ASP.NET Core en la imagen | Imagen de unos 100 MiB | Pendiente |

### 4.4 Java

| Factor | Hipótesis y qué se esperaría ver | Evidencia |
|---|---|---|
| JVM y contexto de Spring | Carga de clases e inicialización de beans: el arranque más lento y la mayor memoria en reposo (heap, metaspace, code cache) | Pendiente |
| JIT C1/C2 escalonado | Si 30 s de calentamiento no bastan, el primer tramo de VUs de la venta flash es más lento que el segundo | Pendiente |
| SerialGC | Pausas de un solo hilo que detienen todo: saltos en el p99 | Pendiente |
| JVM completa en la imagen | La imagen más grande | Pendiente |

Para comprobar las hipótesis de GC y JIT habría que registrar sus eventos durante la medición: `GODEBUG=gctrace=1` en Go, `-Xlog:gc*` y `-Xlog:jit*` en Java, y `dotnet-counters` en .NET. No se hizo, para no alterar lo medido; queda en la sección 6.

## 5. Recomendación para Inventario

**Pendiente: corrida oficial y acuerdo del equipo.** Los criterios, sus pesos y el método de puntaje se fijaron antes de la corrida oficial en el [ADR 0004](adr/0004-lenguaje-inventario.md), para que la recomendación salga de los datos y no al revés. Aquí irá la recomendación con la tabla de puntajes y la referencia a cada cifra.

## 6. Limitaciones y trabajo futuro

**Lo que este benchmark no prueba:**

- **Solo lecturas en memoria.** Inventario escribe: reserva y libera asientos, usa transacciones y debe evitar la sobreventa cuando muchos intentan comprar el mismo asiento. Nada de eso se midió. El costo de la base de datos, de los bloqueos y de la consistencia puede pesar más que la diferencia entre runtimes.
- **El generador comparte la máquina** con el servicio: el mismo kernel, la misma red virtual y la misma caché. Un generador sin CPU suficiente mide al generador (2.6).
- **Corridas cortas y pocas.** 60 s de medición y 3 repeticiones por grupo: no muestran fugas de memoria, crecimiento del heap ni el comportamiento tras horas de uso.
- **Configuración por defecto de cada runtime** (`GOMAXPROCS` 2, Tokio con 1 hilo, GC de cada plataforma), salvo lo listado en 2.3. Ajustarlos podría cambiar el orden.
- **Sin TLS ni autenticación** en el camino medido: con TLS y JWT, cada solicitud cuesta más CPU.
- **Fuera de alcance:** imagen nativa de GraalVM para Java (opcional) y AppHost de Aspire ([ADR 0002](adr/0002-aspire-apphost.md)).

**Pruebas futuras para decidir Inventario con más certeza:**

1. Reservas contra PostgreSQL, con contención sobre el mismo asiento, idempotencia y verificación de que no hay sobreventa.
2. Corridas largas (30 min o más) con los eventos de GC y JIT registrados.
3. Generador en otra máquina (por ejemplo, la e2-medium opcional del enunciado).
4. Java nativo con GraalVM, y `GOMAXPROCS=1` en Go, para separar el efecto del runtime del de su configuración.

## 7. Conclusiones

**Pendiente: corrida oficial.** Cada conclusión citará su tabla o gráfica y las carpetas de `results/raw` de donde sale.

## 8. Anexo: archivos de datos y fuentes

| Ruta | Contenido |
|---|---|
| `results/raw/<lenguaje>/<rpc>/<escenario>/run-<n>/` | Crudos de cada corrida: `manifest.json`, `ghz.json` o `k6-summary.json`, `k6-generador.json` y `k6-raw.csv.gz`, `stats.csv`, `resources.json`, `image.json`, `phases.csv`, logs y `status` |
| `results/processed/` | `corridas.csv` (una fila por corrida, también las no válidas), `agregado.csv`, `tramos.csv`, `condiciones.json`, `tablas.md`; `runs.csv` y `summary.csv` de `summarize.py` |
| `results/charts/*.svg` | Gráficas. El SVG es texto: es a la vez la imagen y su fuente editable, y se regenera con `scripts/graficas.py` |
| `scripts/`, `benchmarks/` | Orquestador, escenarios de ghz y k6, recolector y procesamiento |
| `docs/` | Contrato, metodología, este reporte y ADRs |
