# Servicios de la práctica 5

Los dos servicios gRPC de la Ticketera que construye y despliega el pipeline. Vienen de la fase 2 del proyecto (carpeta `fase2`, commit `eaae804`) con su lógica sin cambios.

## Matriz de servicios

| | Inventario | Pagos |
|---|---|---|
| Lenguaje | Java 21, Spring Boot 4.2.1 | Go 1.26 |
| Qué hace | Asientos numerados: disponibilidad, reserva, confirmación y expiración | Cobra, consulta y revierte el pago de una orden (paso de la Saga orquestada) |
| Carpeta | [inventario/](inventario/) | [pagos/](pagos/) |
| Contrato | [inventario.proto](../proto/inventario.proto), [inventario_interno.proto](../proto/inventario_interno.proto) | [pagos.proto](../proto/pagos.proto) |
| Puerto gRPC | 9090 público, 9091 interno | 9090 |
| Métricas | 8081 | 8081 |
| Liveness | `liveness` | `""` (servidor completo) |
| Readiness | `readiness` (exige PostgreSQL) | `ticketera.v1.PagosService` (exige PostgreSQL y la base migrada) |
| Dependencia obligatoria | PostgreSQL, base y esquema `inventario` | PostgreSQL, base `pagos` |
| Kafka y Schema Registry | No hacen falta para arrancar ni para la salud: los eventos esperan en la Outbox | Igual |
| Migraciones | initContainer con el argumento `migrar` | Al arrancar |
| Dockerfile (contexto `practica5`) | [inventario/Dockerfile](inventario/Dockerfile) | [pagos/Dockerfile](pagos/Dockerfile) |
| Imagen | `ghcr.io/manuel-atz8/ticketera-inventario:<commit>` | `ghcr.io/manuel-atz8/ticketera-pagos:<commit>` |
| Rutas compartidas | `pom.xml`, `mvnw`, `.mvn/`, `proto/`, `avro/`, `comun-eventos/` y los `pom.xml` de los demás módulos | `proto/pagos.proto`, `proto/comun.proto` y dos esquemas de `avro/` |

Los comandos, las rutas de JUnit y las rutas compartidas que usa Jenkins están en [mapa-servicios.txt](../ci/mapa-servicios.txt), que es la fuente de verdad.

## Pruebas

Se corren igual que en Jenkins, desde la raíz del repositorio:

```bash
sh practica5/ci/scripts/ejecutar-pruebas.sh compilar    pagos
sh practica5/ci/scripts/ejecutar-pruebas.sh unitarias   pagos
sh practica5/ci/scripts/ejecutar-pruebas.sh integracion pagos
```

Con `inventario` es lo mismo. El JUnit queda en `practica5/ci/salida/junit/<servicio>-<fase>/`.

### Base de datos de las pruebas de integración

Usan un PostgreSQL 18.7 real. En el agente de Jenkins es el contenedor `postgres` del pod, porque ahí no hay Docker. En un equipo local:

```bash
docker run -d --name p5-pruebas -e POSTGRES_HOST_AUTH_METHOD=trust -p 127.0.0.1:55432:5432 postgres:18.7-alpine
export BD_PRUEBA_HOST=127.0.0.1 BD_PRUEBA_PUERTO=55432 BD_PRUEBA_USUARIO=postgres
export PAGOS_BD_PRUEBA='postgres://postgres@127.0.0.1:55432/postgres?sslmode=disable'
```

| Variable | Servicio | Sin ella |
|---|---|---|
| `BD_PRUEBA_HOST`, `BD_PRUEBA_PUERTO`, `BD_PRUEBA_USUARIO`, `BD_PRUEBA_CONTRASENA` | Inventario | Levanta PostgreSQL con Testcontainers; si tampoco hay Docker, omite las clases |
| `PAGOS_BD_PRUEBA` | Pagos | Las de PostgreSQL usan Testcontainers y la de gRPC se omite |

Cada clase (Inventario) o prueba (Pagos) crea su propia base con un nombre único, así que se pueden repetir contra el mismo servidor. Al terminar la borra, salvo la que comparten las pruebas JDBC de Inventario, que se va con el contenedor.

### Qué prueba la integración

| Servicio | Prueba | Qué comprueba |
|---|---|---|
| Pagos | `TestElServicioAtiendePorGRPCConPostgres` | Levanta el servicio completo en un puerto real: readiness, cobro idempotente, consulta, reversión y `NOT_FOUND` |
| Pagos | Paquete `internal/postgres` | Migraciones, pagos y Outbox contra PostgreSQL |
| Inventario | `MetricasDeLlamadasTest`, `PuertoDeMetricasTest` | Levantan el servicio completo y llaman a los puertos gRPC público (con JWT) e interno |
| Inventario | `ConcurrenciaReservaTest`, `VentaFlashTest`, `AuditoriaSobreventaTest` | Un asiento numerado nunca se vende dos veces |
| Inventario | `ModoDeMigracionTest`, `MigracionesPorModuloTest` | El modo `migrar` que usa el initContainer |

Errores que las pruebas esperan: `NOT_FOUND` (orden o reserva inexistente), `INVALID_ARGUMENT`, `UNAUTHENTICATED` (puerto público de Inventario sin token) y `UNAVAILABLE` (base caída).

## Cambios respecto de la fase 2

| Cambio | Motivo |
|---|---|
| Spring Boot 4.2.0 a 4.2.1 | Trae Tomcat 11.0.30, sin CVE-2026-118028, que Trivy marca CRITICAL |
| Imagen final de Inventario: `java21-debian12` a `java21-debian13` | La base Debian 12 tenía dos CRITICAL, una sin corrección |
| `PostgresDelAgente` y `ConPostgres` (solo pruebas) | Con `@Testcontainers(disabledWithoutDocker = true)`, las clases de integración de Inventario se omitían en el agente y la etapa salía verde sin probar nada |
| `grpc_postgres_test.go` (solo pruebas) | Pagos no tenía una prueba gRPC contra PostgreSQL que corriera sin Docker |
| Se quitaron `corte/` y sus pruebas, y la prueba de Pagos con Kafka en contenedores | Eran del traspaso de datos desde el monolito o exigen Docker; quedan en el repositorio de la fase 2 |

De los módulos `monolito` y `nucleo-*` solo está el `pom.xml`, porque el `pom.xml` padre los lista. `nucleo-plataforma` trae además las migraciones de Catálogo, que `IdsDeCatalogoTest` compara con los asientos sembrados.
