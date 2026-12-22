# Pruebas de los servicios del 21/12/2026

Ensayo local de T14 y T15. **No es la evidencia oficial de las demostraciones**: no intervino Jenkins ni un clúster.

- Código: la carpeta `practica5/servicios` antes de su primer commit, tomada del commit `eaae804` de la fase 2 con los cambios que lista [servicios/README.md](../../servicios/README.md).
- Se usó el mismo script que Jenkins, `ci/scripts/ejecutar-pruebas.sh`, con los comandos de `ci/mapa-servicios.txt`.
- Go 1.26.11, Temurin 21.0.13.1 y Maven 3.9.12.
- Base: un contenedor `postgres:18.7-alpine` sin contraseña y con 384 MB, como el del pod agente. Las pruebas llegaron a él con `BD_PRUEBA_HOST` y `PAGOS_BD_PRUEBA`, no con Testcontainers.

## Resultado

| Servicio | Fase | Pruebas | Con falla | Omitidas | Código |
|---|---|---|---|---|---|
| Pagos | unitarias | 141 | 0 | 20 | 0 |
| Pagos | integración | 33 | 0 | 0 | 0 |
| Inventario | unitarias | 280 | 0 | 0 | 0 |
| Inventario | integración | 104 | 0 | 0 | 0 |

Las 20 omitidas de Pagos son las de PostgreSQL y la de gRPC, que `-short` salta en la fase unitaria y que corren en la de integración.

## Falla temprana

Con una prueba rota a propósito en `servicios/pagos/internal/dominio`:

```text
pagos unitarias: 142 pruebas, 1 con falla, 20 omitidas
ERROR: unitarias de pagos falló (código 1, 1 pruebas con falla)
```

El JUnit quedó con un `<failure>`. La prueba rota se borró al terminar.

## Una prueba inestable, corregida

La primera corrida de integración de Inventario dio 103 de 104. Falló `MetricasDeLlamadasTest.laCancelacionDelClienteSumaUnaSolaVez`.

- **Causa:** una carrera de la prueba, no del servicio. Soltaba el bloqueo de la tabla en cuanto el cliente sabía de la cancelación. A veces el servidor terminaba la consulta antes de recibirla, y contaba `NotFound` en lugar de `Canceled`; el registro muestra esa llamada con 6 ms.
- **Corrección:** la prueba espera 500 ms antes de soltar el bloqueo.
- **Después:** 104 de 104 en la corrida completa, y la clase pasó cuatro veces seguidas.

## Imagen con readiness defectuosa

Binario de Pagos contra PostgreSQL sin TLS, consultado con grpcurl 1.9.3:

| | Proceso | Liveness `""` | Readiness `ticketera.v1.PagosService` |
|---|---|---|---|
| Normal | vivo | `SERVING` | `SERVING` |
| Con `PGSSLMODE=require` | vivo | `SERVING` | `NOT_SERVING` |

Es el defecto de la [demostración 4](../demostraciones.md#4-una-imagen-que-no-pasa-la-readiness-se-revierte-sola).

## Detección de cambios

En un clon temporal, con `ci/scripts/detectar-cambios.sh`:

| Cambio | Servicios marcados |
|---|---|
| `servicios/pagos/cmd/pagos/main.go` | `pagos` |
| `servicios/inventario/.../Aplicacion.java` | `inventario` |
| `proto/comun.proto` | `inventario` y `pagos` |
| Un `.md` | ninguno |
| Un cambio y su reversión | ninguno |

## Imágenes: Kaniko y Trivy

Construidas con Kaniko `v1.29.3-debug` y escaneadas con Trivy 0.77.0, las mismas imágenes del pod agente. Se exportaron a un archivo con `--no-push`: no se publicó nada. Base de Trivy del 22/12/2026, 01:12 UTC, y base de Java de las 00:59 UTC.

| Servicio | Construcción | Imagen final | CRITICAL |
|---|---|---|---|
| Inventario | 121 s | `distroless/java21-debian13`, Tomcat 11.0.30 | 0 |
| Pagos | 69 s | `distroless/static-debian12` | 0 |

Esa imagen de Inventario se arrancó contra PostgreSQL 18.7, con raíz de solo lectura, sin capabilities y con 640 MB, como en staging:

| Paso | Resultado |
|---|---|
| `migrar` | código 0 |
| `liveness` y `readiness` | `SERVING` |
| Sin la base | `readiness` en `NOT_SERVING`; `liveness` sigue en `SERVING` |

La readiness tardó 15 s en notar la caída con `TICKETERA_INVENTARIO_BD_TIEMPO_CONEXION_MS=10000`, el valor del chart, y 6 s con 1000.

## Lo que no se probó aquí

Jenkins, Helm, la publicación en GHCR y el despliegue en `staging` y `produccion`. Las demostraciones siguen pendientes en [demostraciones.md](../demostraciones.md).
