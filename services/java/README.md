# Servicio de eventos — Spring Boot (Java)

Implementación Java del contrato compartido `proto/evento.proto` (ver
`docs/contrato.md`). Mismo comportamiento que Go, Rust y .NET: JSON de 1,000
eventos cargado en memoria al arrancar, índice por ID, lista de los primeros 50 en
orden original, salud estándar `grpc.health.v1.Health`.

| Elemento | Valor |
|---|---|
| Versiones | Java 21 (LTS), Spring Boot 4.2.0, spring-grpc 1.1.2, grpc-java 1.84.1 |
| Puerto | `GRPC_PORT` (50051), HTTP/2 sin TLS |
| Dataset | `EVENTOS_PATH` (`/data/eventos.json`), se monta en el contenedor |
| Imagen | `ticketera/eventos-java:1.0.0`, base distroless Java 21, usuario 65532 |

## Estructura

- `data/EventosMemoria.java`: lee y valida el JSON una sola vez (arreglo de al
  menos 50 eventos, campos de texto presentes, IDs no vacíos y únicos, fecha UTC
  `yyyy-MM-ddTHH:mm:ssZ`). Guarda una lista inmutable en orden y un `Map` por ID.
  Si el archivo falta o es inválido, Spring no arranca y el proceso sale con código 1.
- `grpc/EventoGrpcService.java`: `ObtenerEvento` (ID vacío → `INVALID_ARGUMENT`,
  inexistente → `NOT_FOUND`, búsqueda exacta) y `ListarEventos` (50 eventos). Igual
  que Go y Rust, construye un mensaje protobuf nuevo por respuesta; no guarda
  respuestas serializadas, no escribe logs por solicitud y no tiene retrasos.
- `salud/SaludGrpc.java` y `salud/EstadoDeSalud.java`: `HealthStatusManager` de
  grpc-java. Estado `NOT_SERVING` al crearse; `SERVING` para `""` y
  `ticketera.v1.EventoService` cuando el servidor gRPC empieza a escuchar
  (`GrpcServerStartedEvent`); `NOT_SERVING` definitivo al apagarse. Otro nombre de
  servicio → `NOT_FOUND`.

`application.properties` desactiva dos funciones que Spring trae por defecto y las
otras implementaciones no tienen:

- Reflexión gRPC (`spring.grpc.server.reflection.enabled=false`).
- Health automático (`spring.grpc.server.health.enabled=false`): depende de
  Actuator y publica el estado cada 5 s con 5 s de retraso inicial, lo que sumaría
  hasta 5 s al tiempo de arranque medido.

## Compilar y probar

Con Java 21 o superior y Maven, desde `services/java/`:

```bash
mvn clean verify
```

Las 14 pruebas cubren los casos 1–10 de `docs/contrato.md`: carga y rechazo de
datasets inválidos, ambos RPC y sus códigos de error (sin red y por red), salud
`SERVING`/`NOT_FOUND`, ciclo `NOT_SERVING → SERVING → NOT_SERVING`, ausencia de
reflexión y fallo de arranque sin dataset. Para ejecutar el JAR local:

```bash
EVENTOS_PATH=../../data/eventos.json java -jar target/eventos-java.jar
```

## Contenedor

Contexto de build: raíz del repositorio.

```bash
docker build -f services/java/Dockerfile -t ticketera/eventos-java:1.0.0 .
docker build -f services/java/Dockerfile --target test .   # pruebas dentro de Docker
docker run --rm --cpus 1 --memory 512m -v "$PWD/data:/data:ro" ticketera/eventos-java:1.0.0
```

- Multi-stage: `maven:3.9.16-eclipse-temurin-21-noble` compila; la imagen final
  solo lleva el JAR extraído con `jarmode=tools extract` (`eventos-java.jar` +
  `lib/`), que arranca más rápido que el JAR anidado.
- Final `gcr.io/distroless/java21-debian12:nonroot` fijada por digest (Temurin
  21.0.10): sin shell ni gestor de paquetes, usuario 65532. Base de 261 MB frente
  a 424 MB de `eclipse-temurin:21.0.13_9-jre-noble` (tamaños de `docker image
  inspect`, sin comprimir).
- `Dockerfile.dockerignore` limita el contexto a `proto/`, `data/`, `pom.xml` y
  `src/`.
- La salud se consulta desde fuera con un cliente gRPC (la imagen no tiene shell).

### Opciones de la JVM

Se definen en `JAVA_TOOL_OPTIONS`, así se pueden cambiar desde Compose sin
reconstruir la imagen. La JVM imprime `Picked up JAVA_TOOL_OPTIONS: ...` al iniciar.

| Opción | Motivo |
|---|---|
| `-XX:+UseSerialGC` | Con menos de 2 CPU la JVM ya elige SerialGC; se fija para no depender de la ergonomía. |
| `-XX:MaxRAMPercentage=60` | Heap máximo ≈ 307 MB de 512 MB. Quedan ≈ 200 MB fuera del heap para metaspace, code cache, pilas de hilos y buffers directos de Netty. |
| `-XX:+ExitOnOutOfMemoryError` | Ante un OOM del heap el proceso termina y el fallo se ve en Compose, en vez de seguir degradado. |

La JVM lee el límite de CPU (cuota CFS) y de memoria del cgroup, así que con
`cpus: 1.0` ve un procesador activo.

## Comprobación local (7/12/2026, no es medición)

Con `--cpus 1 --memory 512m`: `SERVING` a los ≈ 2.6 s del inicio del proceso
según el log de Spring; ≈ 189 MiB de memoria en reposo según `docker stats`; los
dos RPC y los códigos `InvalidArgument`/`NotFound` respondieron con ghz; dataset
inexistente → código de salida 1. Imagen final: 313 MB (`docker image inspect`).
Los valores oficiales salen del benchmark del equipo.

## Pendiente de integración

- Servicio en `docker-compose.yml` (integrante 2): montar `./data:/data:ro`,
  límites `cpus: 1.0` y `mem_limit: 512m`, alias de red común.
- Batería de equivalencia entre los cuatro servicios (integrantes 1 y 3).
- GraalVM nativo: opcional, no sustituye la medición en JVM.
