# Ensayo de construcción y escaneo de imágenes del 21/12/2026

Ensayo local en el clúster kind `ticketera-p5`, namespace `jenkins`. **No es la evidencia oficial**: el Jenkinsfile todavía no existía, así que

- Kaniko y Trivy corrieron como pods sueltos, con la identidad que tendrán en el pod agente (`jenkins-agente`, sin token montado);
- el contexto fue la carpeta `fase2` del repositorio del proyecto en el commit `50fc495`, empaquetada con `git archive` (los mismos archivos que deja un checkout);
- no se publicó nada (`--no-push`): Kaniko dejó la imagen como tarball en un volumen y Trivy la leyó de ahí.

Horas en UTC (Guatemala = UTC-6). Las salidas están recortadas a las líneas que importan; ningún valor se cambió.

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
- **No comprobado**: que Inventario arranque con la base Debian 13. Esa construcción no se llegó a hacer (ver la sección siguiente).

## Memoria

A las 01:51:54 el kernel del equipo se quedó sin memoria (OOM global) y mató el sidecar `config-reload` del pod `jenkins-0`. A las 02:00 el equipo se reinició. En ese momento, además de este clúster, corrían otro clúster kind y otros contenedores.

Al volver se borraron los pods y el volumen de la prueba, las réplicas de Inventario se devolvieron a 1 y 2, y el nodo se detuvo.

Consecuencias para la calificación:

- Construir solo con este clúster encendido.
- Con `containerCap: 2`, dos construcciones de Inventario al mismo tiempo duplican ese consumo.
