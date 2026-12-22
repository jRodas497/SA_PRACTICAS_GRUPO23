# Pipeline de la práctica 5: carpeta `ci`

Aquí está todo lo que usa el `Jenkinsfile` (en `practica5/Jenkinsfile`) para probar, construir, escanear y desplegar los servicios. La explicación completa del flujo está en [../docs/pipeline.md](../docs/pipeline.md); este archivo dice qué hace cada pieza y cómo se corre.

## Archivos

| Archivo | Para qué sirve |
|---|---|
| [mapa-servicios.txt](mapa-servicios.txt) | Una línea por servicio con sus rutas, comandos, Dockerfile, chart, release y servicio de health. Es lo único que hay que tocar para sumar un servicio |
| [agente/pod-agente.yaml](agente/pod-agente.yaml) | Pod de cada ejecución: un contenedor por herramienta, con imágenes fijadas por tag y digest |
| [proto/health.proto](proto/health.proto) | `grpc.health.v1` estándar; grpcurl lo usa en el smoke porque Pagos no publica reflexión |
| [scripts/lib-comun.sh](scripts/lib-comun.sh) | Funciones comunes: lectura del mapa, estado por servicio, consulta al registro y lectura del historial de Helm |
| [scripts/detectar-cambios.sh](scripts/detectar-cambios.sh) | Decide qué servicios se procesan comparando el árbol de la base con HEAD |
| [scripts/ejecutar-pruebas.sh](scripts/ejecutar-pruebas.sh) | Compila y corre las pruebas unitarias o de integración de un servicio y recoge el JUnit |
| [scripts/go-a-junit.sh](scripts/go-a-junit.sh) | Convierte la salida de `go test -v` en JUnit XML |
| [scripts/construir-imagen.sh](scripts/construir-imagen.sh) | `existe` consulta el tag, `construir` usa Kaniko, `verificar` compara el digest del registro |
| [scripts/escanear-imagen.sh](scripts/escanear-imagen.sh) | Trivy sobre la imagen por su digest; falla con CRITICAL o si el digest escaneado no coincide |
| [scripts/desplegar.sh](scripts/desplegar.sh) | Valida y despliega con `helm upgrade --install --atomic --wait` |
| [scripts/smoke.sh](scripts/smoke.sh) | Llama al health check con grpcurl y reintenta |
| [scripts/rollback.sh](scripts/rollback.sh) | Vuelve a la revisión sana (o desinstala una primera instalación); también sirve para el rollback manual |
| [scripts/evidencia.sh](scripts/evidencia.sh) | Guarda datos globales y arma `evidencia.json` |
| [pruebas/](pruebas/) | Pruebas de los scripts, con su propio ejecutor |

La validación del chart usa `practica5/scripts/revisar-chart.sh` de la plataforma; corre sin cambios en el contenedor de Helm.

## Cómo se usa cada script

Todos son `sh` (POSIX), se corren desde la raíz del repositorio y escriben en `practica5/ci/salida/` (reportes, estado y evidencia) y `practica5/ci/cache/` (dependencias y base de Trivy). Las dos carpetas están en el `.gitignore` de `ci`.

| Comando | Qué hace |
|---|---|
| `sh practica5/ci/scripts/detectar-cambios.sh` | Imprime los servicios afectados con su razón y los deja en `salida/afectados.txt` |
| `sh practica5/ci/scripts/ejecutar-pruebas.sh compilar\|unitarias\|integracion SERVICIO` | Corre el comando del mapa y guarda el resultado |
| `sh practica5/ci/scripts/construir-imagen.sh existe\|construir\|verificar SERVICIO` | Los tres pasos de la imagen; se corren en el contenedor de Helm, Kaniko y Helm, en ese orden |
| `sh practica5/ci/scripts/escanear-imagen.sh SERVICIO` | Escanea `<imagen>@<digest>` con `--timeout 10m`; la primera vez baja la base de vulnerabilidades |
| `sh practica5/ci/scripts/desplegar.sh SERVICIO staging\|produccion` | Valida y despliega |
| `sh practica5/ci/scripts/smoke.sh SERVICIO AMBIENTE [PREFIJO]` | Health check con reintentos |
| `sh practica5/ci/scripts/rollback.sh automatico SERVICIO AMBIENTE` | Después de un smoke fallido |
| `sh practica5/ci/scripts/rollback.sh manual SERVICIO AMBIENTE [REVISION]` | Muestra `helm history` y hace `helm rollback`; sin revisión elige la última sana anterior a la activa |
| `sh practica5/ci/scripts/evidencia.sh global CLAVE VALOR` / `generar RESULTADO` | Guarda un dato o escribe `salida/evidencia.json` |

## Variables

| Variable | Quién la define | Uso |
|---|---|---|
| `REGISTRO` | Jenkinsfile (`ghcr.io/manuel-atz8`) | Las imágenes son `$REGISTRO/ticketera-<servicio>` |
| `TAG` | Jenkinsfile (`git rev-parse --short=7 HEAD`) | Tag de la imagen y descripción de la revisión de Helm |
| `COMMIT` | Jenkinsfile | Etiqueta `org.opencontainers.image.revision` de la imagen |
| `REG_USUARIO`, `REG_TOKEN` | `withCredentials` con `registro-imagenes` | Kaniko, Trivy y la consulta al registro; nunca van por argumentos |
| `KUBECONFIG` | `withCredentials` con `kubeconfig-despliegue` | Ruta del archivo; Helm lo usa solo en `desplegar.sh` y `rollback.sh` |
| `GIT_PREVIOUS_SUCCESSFUL_COMMIT`, `BRANCH_NAME`, `CHANGE_TARGET` | Jenkins | Base de la comparación |
| `P5_FORZAR_TODO` | Parámetro `FORZAR_TODO` | Procesa todos los servicios |
| `INTEGRACION_EXIGIR_EJECUCION` | Jenkinsfile (`1`) | Con `1`, falla si la integración omite todas sus pruebas |
| `SMOKE_INTENTOS`, `SMOKE_PAUSA` | opcionales (12 y 5 s) | Reintentos del smoke |
| `P5_RAIZ`, `P5_MAPA`, `P5_SALIDA`, `P5_CACHE` | opcionales | Cambian las rutas; las pruebas las usan para trabajar en carpetas temporales |
| `P5_REGISTRO_INSEGURO=1` | solo pruebas | Usa HTTP y no verifica TLS; es para un registro local sin autenticación |

## Credenciales

El pipeline usa dos credenciales de Jenkins, ya creadas por la plataforma: `registro-imagenes` (usuario y token con permiso para publicar paquetes) y `kubeconfig-despliegue` (archivo con el kubeconfig de la ServiceAccount `jenkins-despliegue`). Ningún valor está en el repositorio ni en el Jenkinsfile. Los scripts empiezan con `set +x` para que Jenkins no muestre nada, y el archivo de autenticación de Kaniko se escribe en una carpeta temporal que se borra al terminar.

## Pruebas

```bash
sh practica5/ci/pruebas/ejecutar.sh
P5_PRUEBAS_DOCKER=1 sh practica5/ci/pruebas/ejecutar.sh docker
```

La primera línea corre todo lo que no necesita Docker (detección de cambios con repos git temporales, conversor de Go, pruebas con helm, grpcurl y curl simulados, y revisiones estáticas del repositorio). La segunda levanta un registro local sin autenticación (`p5ci-registro`) y prueba Kaniko y Trivy de verdad; se borra todo al terminar. Kaniko siempre recibe `--ignore-path=/product_uuid` y `--ignore-path=/product_name`: en kind esos dos archivos están montados en la raíz del contenedor y Kaniko no puede borrarlos entre etapas del Dockerfile (`unlinkat //product_uuid: device or resource busy`). Fuera de kind no cambian nada. Si hace falta, `shellcheck practica5/ci/scripts/*.sh practica5/ci/pruebas/*.sh` revisa los scripts con las opciones de `.shellcheckrc`.

Las pruebas con stubs no son una prueba de despliegue real: el formato de `helm history` de Helm 4 se comprueba en el primer despliegue en Jenkins.

## Agregar un servicio

1. Una línea nueva en `mapa-servicios.txt` con sus 16 campos (los comandos no pueden llevar `|`).
2. El contenedor de compilación del mapa tiene que existir en `agente/pod-agente.yaml`.
3. Sus values en `practica5/helm/valores/<servicio>/`.
