# Ensayo de construcción y escaneo de imágenes del 21/12/2026

Ensayo local en el clúster kind `ticketera-p5`, namespace `jenkins`. **No es la evidencia oficial**: el Jenkinsfile todavía no existía, así que

- Kaniko y Trivy corrieron como pods sueltos, con la identidad que tendrán en el pod agente (`jenkins-agente`, sin token montado);
- el contexto fue la carpeta `fase2` del repositorio del proyecto en el commit `50fc495`, empaquetada con `git archive` (los mismos archivos que deja un checkout);
- no se publicó nada (`--no-push`): Kaniko dejó la imagen como tarball en un volumen y Trivy la leyó de ahí.

Horas en UTC: en UTC ya era el 22/12, y en Guatemala (UTC-6) era la noche del 21/12. Las salidas están recortadas a las líneas que importan; ningún valor se cambió.

## Versiones

| Herramienta | Imagen |
|---|---|
| Kaniko | `ghcr.io/osscontainertools/kaniko:v1.29.3-debug@sha256:b9229ece04c20943b9e18b01d7d9872ad65dcc633681a5109022f65b545c02a9` |
| Trivy | `aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36` |

- El repositorio original de Kaniko (`GoogleContainerTools/kaniko`) está archivado desde el 3 de junio de 2025; su última versión es la v1.24.0. El fork `osscontainertools/kaniko` sigue publicando imágenes (v1.29.3, del 6/12/2026). El fork de Chainguard no publica imágenes gratuitas.
- La variante `-debug` trae un shell (busybox). Jenkins lo necesita para correr pasos `sh` dentro del contenedor.

## Pod Security

Kaniko corre como root, sin `privileged`. El namespace `jenkins` (`enforce: baseline`) lo admite y solo avisa de lo que violaría `restricted`:

```text
Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
```

## Kaniko en kind: `/product_uuid`

Primer intento con Pagos, a las 01:36:

```text
INFO[0002] Using dockerignore file: /kaniko/Dockerfile.dockerignore
INFO[0033] RUN --mount=type=cache,target=/go/pkg/mod go mod download
INFO[0096] Deleting filesystem...
error building image: deleting file system after stage 0: unlinkat //product_uuid: device or resource busy
```

Causa: kind registra en containerd un hook (`/kind/bin/mount-product-files.sh`) que copia `/product_uuid` y `/product_name` en la raíz de cada contenedor y los monta sobre `/sys/class/dmi/id/`. Entre una etapa y otra del Dockerfile, Kaniko borra el sistema de archivos del contenedor y no puede borrar un archivo que está montado.

Corrección: `--ignore-path=/product_uuid --ignore-path=/product_name`. Solo hace falta en kind.

## Construcción

```bash
/kaniko/executor --context=tar://stdin --dockerfile=servicios/<servicio>/Dockerfile \
  --destination=registro.local/ticketera-<servicio>:50fc495 --no-push \
  --tar-path=/salida/<servicio>.tar --digest-file=/salida/<servicio>.digest \
  --ignore-path=/product_uuid --ignore-path=/product_name
```

| Servicio | Inicio | Duración | Resultado | Límite de memoria |
|---|---|---|---|---|
| pagos | 01:38:17 | 111 s | `Completed`, código 0; tarball de 11 081 728 bytes; digest `sha256:34b87b47fef9f98fa7ef35f966382db2a9526dbf85181434477c173009f39635` | 2Gi |
| inventario | 01:41:49 | 133 s, de ellos 97 s del paso de Maven | `Completed`, código 0 | 2560Mi |

- Los dos servicios usaron su propio `Dockerfile.dockerignore` (`Using dockerignore file: /kaniko/Dockerfile.dockerignore`) y sus `RUN --mount=type=cache` corrieron sin cambios en los Dockerfiles.
- Durante la construcción de Inventario el nodo llegó a 1,94 GiB como máximo (`docker stats` cada 5 s). Los pods de Inventario de staging y produccion estaban escalados a 0 para la prueba.

## Trivy

```bash
trivy image --input /salida/<servicio>.tar --scanners vuln --severity CRITICAL --exit-code 1 --no-progress
```

| Servicio | Inicio | Duración (incluye descargar las bases de datos de Trivy) | Código | CRITICAL |
|---|---|---|---|---|
| pagos | 01:40:34 | 37 s | 0 | 0 (Debian 12.15 y binario Go) |
| inventario | 01:44:13 | 116 s | 1 | 2, las dos en la imagen base; 0 en los jar |

```text
/s/inventario.tar (debian 12.13)
Total: 2 (CRITICAL: 2)
│ libbrotli1 │ CVE-2026-111497 │ CRITICAL │ fixed        │ 1.0.9-2+b6      │ 1.0.9-2+deb12u1 │ brotli: Out-of-Bounds Write in Google Brotli Decoder
│ zlib1g     │ CVE-2023-45853  │          │ will_not_fix │ 1:1.2.13.dfsg-1 │                 │ zlib: integer overflow and resultant heap-based buffer
```

Con estas reglas, el pipeline publicaría Pagos y detendría Inventario antes de publicarlo.

### Bases posibles para Inventario

Escaneadas el mismo día con la misma versión de Trivy:

| Imagen | Debian | CRITICAL |
|---|---|---|
| `gcr.io/distroless/java21-debian12:nonroot@sha256:7e37784d94dccbf5ccb195c73b295f5ad00cd266512dfbac12eb9c3c28f8077d` (la que fija el Dockerfile, y la más reciente de esa etiqueta) | 12.13 | 2 |
| `gcr.io/distroless/java21-debian13:nonroot@sha256:249e69f52732caa6fe4d316fbad209a624ca9652f9c3f61a0dfc91105bdee0e3` | 13.8 | 0 |

- Actualizar el digest de la base Debian 12 no corrige nada: ya es el más reciente.
- `--ignore-unfixed` tampoco alcanza: la CVE de `libbrotli1` tiene corrección en Debian, pero todavía no llegó a esa imagen.
- La base Debian 13 trae `/usr/bin/java`, la ruta que usa el `ENTRYPOINT`.
- Inventario arranca con la base Debian 13, pero sigue sin pasar Trivy por un jar: ver [Inventario con la base Debian 13](#inventario-con-la-base-debian-13).

## Memoria

A las 01:51:54 el kernel del equipo se quedó sin memoria (OOM global) y mató el sidecar `config-reload` del pod `jenkins-0`. A las 02:00 el equipo se reinició. En ese momento, además de este clúster, corrían otro clúster kind y otros contenedores.

Al volver se borraron los pods y el volumen de la prueba, las réplicas de Inventario se devolvieron a 1 y 2, y el nodo se detuvo.

Consecuencias para la calificación:

- Construir solo con este clúster encendido.
- Con `containerCap: 2`, dos construcciones de Inventario al mismo tiempo duplican ese consumo.

## Inventario con la base Debian 13

Después del reinicio, entre las 02:11 y las 02:20, con poca memoria libre en el equipo. Para no encender el clúster ni compilar con Maven, la prueba se hizo con Docker:

- La imagen se armó con la etapa final del Dockerfile de Inventario, cambiando solo el `FROM` por `gcr.io/distroless/java21-debian13:nonroot@sha256:249e69f52732caa6fe4d316fbad209a624ca9652f9c3f61a0dfc91105bdee0e3`. `/app` se copió de la imagen publicada de la fase 2 (`ghcr.io/isaacloarca/ticketera-inventario:eaae804353e4`). `ENV`, `EXPOSE`, `USER` y `ENTRYPOINT` quedaron iguales.
- La base fue un PostgreSQL 17.12, la misma imagen del chart `base-datos`, inicializado con su script.
- Los contenedores corrieron con lo que el chart pone en el pod de staging:
  - usuario 65532;
  - raíz de solo lectura con `/tmp` aparte;
  - sin capabilities y con `no-new-privileges`;
  - 640 MiB y 1 CPU;
  - las variables del ConfigMap.
- Esta prueba no cubre la admisión de Pod Security ni las sondas del kubelet. Esas dependen de la especificación del pod, que no cambia con la base.

```bash
docker run --user 65532:65532 --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
  --memory 640m --cpus 1 --env-file <ConfigMap de staging> --env-file <secreto de prueba> <imagen> [migrar]
```

La salud se consultó cada 2 s con grpcurl. Como control se repitió lo mismo con la imagen publicada (Debian 12):

| Paso | Debian 13 | Debian 12 (control) |
|---|---|---|
| Java | Temurin 21.0.13.1 | Temurin 21.0.10 |
| `migrar` | Código 0 en 4 s; aplica la versión 1 del esquema `inventario` | Código 0 en 4 s; el esquema ya estaba al día |
| Arranque | `Started Aplicacion in 5.207 seconds`; `readiness` en `SERVING` a los 11 s de lanzar el contenedor | `Started Aplicacion in 6.297 seconds`; `SERVING` a los 15 s |
| Memoria en reposo | 198 MiB de 640 MiB | 190 MiB de 640 MiB |
| Líneas `WARN` o `ERROR` | 0 | 0 |

```text
liveness:  {"status":"SERVING"}
readiness: {"status":"SERVING"}
```

Una llamada sin token a Inventario responde `Unauthenticated` (`El token falta o no es válido`). Eso muestra que el servidor gRPC y la validación de JWT funcionan sobre la base nueva.

### Trivy con la base de datos del 22/12

La imagen nueva se escaneó como lo hará el pipeline: un tarball de la imagen con `--input` y las mismas opciones. Empezó a las 02:14:15 y terminó con código 1 en 158 s. De esos, unos 2 min 15 s fueron para descargar la base Java de Trivy.

```text
Vulnerability DB  UpdatedAt: 2026-12-22 01:12:17 UTC
Java DB           UpdatedAt: 2026-12-22 00:59:44 UTC

/s/inventario-d13.tar (debian 13.8)       0
app/lib/tomcat-embed-core-11.0.27.jar     1
org.apache.tomcat.embed:tomcat-embed-core │ CVE-2026-118028 │ CRITICAL │ fixed │ 11.0.27 │ 11.0.29, 10.1.62, 9.0.124
```

Con la misma base de datos:

| Imagen | Código | CRITICAL |
|---|---|---|
| Inventario con Debian 13 (esta prueba) | 1 | 1: `tomcat-embed-core` 11.0.27 |
| Inventario publicada, Debian 12 (`eaae804353e4`) | 1 | 3: `libbrotli1`, `zlib1g` y `tomcat-embed-core` |
| Pagos publicada (`096235512583`) | 0 | 0 |

- A las 01:44 los jar de Inventario daban 0. Los `pom.xml` son iguales en `50fc495` (lo que construyó Kaniko) y en `eaae804` (la imagen publicada), así que la versión de Tomcat es la misma. Entre los dos escaneos solo cambió la base de datos que descargó Trivy; la del primero no quedó registrada. La CVE se publicó el 19/11/2026.
- Tomcat llega con Spring Boot 4.2.0 (`tomcat.version` 11.0.27). Spring Boot 4.2.1 ya está publicado y trae Tomcat 11.0.30.
- **No comprobado**: compilar Inventario con Spring Boot 4.2.1. Con la memoria del equipo al límite no se corrió Maven.
- HIGH no detiene el pipeline. La imagen Debian 13 tiene 9 HIGH en la base, todos sin corrección (`libexpat1`, `libuuid1`). Tiene 4 más en jar, todos con corrección: `lz4-java`, `guava` y `snappy-java`.
- Consecuencia: el resultado de Trivy cambia sin que cambie el código. Un build que pasó un día puede fallar al siguiente.
