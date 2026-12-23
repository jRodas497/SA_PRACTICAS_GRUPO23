# Práctica 5: pipeline CI/CD

Pipeline de Jenkins que prueba, construye, escanea y despliega los servicios Inventario y Pagos. Todo está definido en [../Jenkinsfile](../Jenkinsfile) y en la carpeta [../ci/](../ci/); aquí se explica cómo funciona y qué hacer cuando algo falla.

## Índice

1. [Introducción](#1-introducción)
2. [Ramas y ambientes](#2-ramas-y-ambientes)
3. [Etapas](#3-etapas)
4. [Detección de cambios](#4-detección-de-cambios)
5. [Imagen y seguridad](#5-imagen-y-seguridad)
6. [Entrega](#6-entrega)
7. [Rollback automático y manual](#7-rollback-automático-y-manual)
8. [Límites de `--atomic`](#8-límites-de---atomic)
9. [Credenciales y permisos](#9-credenciales-y-permisos)
10. [Prerrequisitos](#10-prerrequisitos)
11. [Fallas comunes](#11-fallas-comunes)
12. [Conclusiones](#12-conclusiones)

## 1. Introducción

![Diagrama del pipeline](diagramas/pipeline.png)

Fuente editable: [diagramas/pipeline.drawio](diagramas/pipeline.drawio).

El job es un Multibranch Pipeline (`ticketera-p5`) que revisa el repositorio cada minuto. Cada ejecución levanta un solo pod agente con un contenedor por herramienta y lo borra al terminar:

| Contenedor | Herramienta | Para qué |
|---|---|---|
| `jnlp` | agente de Jenkins con git | checkout y detección de cambios |
| `maven` | JDK 21 y Maven 3.9.12 | compilar y probar Inventario |
| `go` | Go 1.26 | compilar y probar Pagos |
| `kaniko` | Kaniko, imagen `debug` | construir y publicar imágenes sin Docker daemon |
| `trivy` | Trivy 0.77.0 | escanear la imagen |
| `helm` | Helm 4.3.3 (trae curl y git) | validar el chart, consultar el registro y desplegar |
| `grpcurl` | grpcurl 1.9.3 | smoke contra el health check |
| `postgres` | PostgreSQL 18.7 | base efímera para las pruebas de integración |

Todas las imágenes están fijadas por tag y digest en [../ci/agente/pod-agente.yaml](../ci/agente/pod-agente.yaml), y cada contenedor tiene requests y limits. El pod usa la ServiceAccount `jenkins-agente`, que no tiene permisos ni monta su token. No hay hostPath ni socket de Docker; Kaniko corre como root dentro de su contenedor pero sin `privileged`.

Los servicios se procesan uno tras otro, nunca en paralelo, y todo lo que se puede decidir con lógica de shell está en los scripts de `ci/scripts` y no en el Jenkinsfile, para poder probarlo sin Jenkins.

## 2. Ramas y ambientes

| Rama | Qué hace | Ambiente |
|---|---|---|
| `develop` | compila, prueba, construye, escanea y despliega | `staging` |
| `main` | igual, pero antes de desplegar espera una aprobación manual de hasta 30 minutos | `produccion` |
| cualquier otra rama o PR | solo compila, prueba y valida el chart; no publica imagen ni despliega | ninguno |

Jenkins solo descubre `develop` y `main`; lo de las otras ramas es una protección por si alguna llegara. El pipeline nunca toca un ambiente que no corresponda a su rama.

## 3. Etapas

| Etapa | Qué pasa | Si falla |
|---|---|---|
| Checkout | `checkout scm`, el tag es `git rev-parse --short=7 HEAD` y se calcula el ambiente | no sigue |
| Detección de cambios | decide qué servicios se procesan (sección 4) | no sigue |
| Compilación | el comando de build del mapa, en el contenedor del lenguaje | no hay imagen |
| Pruebas unitarias | corre las pruebas y publica el JUnit en Jenkins | no hay imagen |
| Pruebas de integración | corre las pruebas que necesitan PostgreSQL, contra el contenedor `postgres` del pod | no hay imagen |
| Validación del chart | `practica5/scripts/revisar-chart.sh` con el tag: `helm lint` y `helm template` de los dos servicios en los dos ambientes | no hay imagen |
| Imagen | existencia del tag, Kaniko y verificación del digest (solo `develop` y `main`) | no se escanea ni se despliega |
| Escaneo | Trivy sobre la imagen por su digest | no se despliega |
| Aprobación | solo en `main`: paso `input` con 30 minutos de plazo | si nadie aprueba, la ejecución se aborta |
| Despliegue | `helm upgrade --install`, smoke y rollback si hace falta | el build queda en FAILURE |

Las etapas recorren todos los servicios afectados antes de pasar a la siguiente. Por eso, si una prueba de cualquier servicio falla, no se construye ninguna imagen. La compilación y las pruebas corren en los contenedores del lenguaje de cada servicio, y las dependencias de Maven y de Go se descargan dentro del workspace del pod.

Cada servicio deja su estado en `ci/salida/estado/<servicio>.env` y al final se escribe `ci/salida/evidencia.json` (rama, commit, servicios y razones, imagen, tag, digests, namespace, revisión previa y nueva, descripción de la revisión, tiempos, resultado de pruebas, escaneo y smoke, y el rollback si hubo). Jenkins archiva toda la carpeta `salida` como artefacto, incluidos los reportes de Trivy.

Los reportes JUnit se publican en el bloque `post` de cada etapa de pruebas, así que quedan en Jenkins aunque la etapa falle. El `allowEmptyResults: true` es solo porque esa etapa puede terminar antes de generar un reporte; el script ya falla si una fase no produce ninguna prueba.

## 4. Detección de cambios

[detectar-cambios.sh](../ci/scripts/detectar-cambios.sh) compara árboles, no solo el último commit, para que cuenten los merges y todo lo acumulado desde la última ejecución buena.

La base de la comparación es, en este orden:

1. `GIT_PREVIOUS_SUCCESSFUL_COMMIT`, si existe y el objeto está en el repositorio.
2. En una rama que no es `develop` ni `main`, el `merge-base` con `origin/develop` (o con `CHANGE_TARGET` si existe).
3. Si no hay una base confiable, se procesan todos los servicios.

Después hace `git diff --name-only <base> HEAD` y clasifica cada archivo:

| Cambio | Efecto |
|---|---|
| `*.md` y `practica5/docs/**` | no se procesa nada; el build termina sin etapas pesadas |
| `practica5/Jenkinsfile` y `practica5/ci/**` (menos `ci/pruebas/`, `ci/salida/`, `ci/cache/`, `ci/.gitignore`, `ci/.shellcheckrc` y los `.md`) | todos los servicios |
| `practica5/helm/ticketera-servicio/**` | todos los servicios |
| `practica5/helm/valores/<servicio>/**` | ese servicio, para que el tag del commit siempre exista en el registro |
| la carpeta de fuentes de un servicio | ese servicio |
| una ruta compartida (`.proto`, módulos comunes) | los servicios que la declaran en el mapa |
| `practica5/scripts/**`, `practica5/infra/**`, `practica5/helm/base-datos/**` | nada; son de la plataforma |
| fuera de `practica5` | nada |

El resultado se imprime en el log con la razón de cada servicio. El parámetro `FORZAR_TODO` procesa todos aunque no haya cambios (por ejemplo para repetir un despliegue de un commit ya construido).

## 5. Imagen y seguridad

Para cada servicio afectado, en este orden:

1. **Existencia del tag.** `construir-imagen.sh existe` hace un `HEAD` al manifiesto del tag en la API del registro, con el flujo normal de autenticación (reto `WWW-Authenticate` y token pedido con Basic). Las credenciales van a curl por la entrada estándar, no por argumentos. Un 404 significa que no existe; cualquier otra respuesta que no sea 200 es un error y no se asume nada.
2. **Kaniko.** Si el tag no existe, Kaniko construye y publica en una sola ejecución (`--destination` con el tag del commit y `--digest-file` con el digest exacto de lo que empujó). No hay Docker daemon ni socket. Kaniko siempre lleva `--ignore-path=/product_uuid` y `--ignore-path=/product_name`: en kind, containerd monta esos dos archivos en la raíz de cada contenedor y entre etapa y etapa Kaniko intenta borrarlos, con lo que el build falla con `unlinkat //product_uuid: device or resource busy`. Fuera de kind las opciones no hacen nada. Los Dockerfile usan `RUN --mount=type=cache`; esta versión de Kaniko lo acepta y construye bien, pero no hay que contar con reutilizar ese cache entre ejecuciones.
3. **Verificación.** `construir-imagen.sh verificar` pregunta de nuevo al registro y exige que el tag apunte al digest que guardó Kaniko.
4. **Trivy.** Escanea `<imagen>@<digest>` solo por CRITICAL y con `--exit-code 1`. Guarda el reporte en JSON y en tabla como artefacto. Si hay una vulnerabilidad crítica el pipeline falla y no pasa a ninguna etapa de entrega.
5. **Equivalencia por digest.** El digest de Kaniko, el que Trivy anota en su reporte, el que tiene el tag justo antes de desplegar y el que se le pasa a Helm como `imagen.digest` tienen que ser el mismo. Si alguno difiere, el build falla y no se despliega.

**Tags inmutables.** El tag es el hash corto del commit; nunca `latest`. Si el tag ya existe, no se reconstruye ni se republica: se escanea esa imagen y se usa su digest. Si hace falta una imagen distinta, hace falta un commit nuevo.

**Límite que hay que tener presente.** Kaniko publica la imagen antes de que Trivy la escanee, porque con las herramientas permitidas no hay una forma de escanear sin publicar. Si el escaneo falla, la imagen queda en el registro, pero nunca se despliega. Quien use el registro tiene que mirar el reporte, no solo la existencia del tag.

**Trivy.** Se usa la 0.77.0, fijada por tag y digest. Antes de elegirla se comprobó que el tag apunta a ese digest y se leyeron los avisos de seguridad del repositorio de Trivy. El incidente de marzo de 2026 (GHSA-69fq-xp46-6x23) afectó a las versiones 0.69.4, 0.69.5 y 0.69.6, y la 0.77.0 (publicada el 1 de diciembre de 2026) es posterior; los demás avisos que figuran (GHSA-q3fv-x8vg-qqm4, GHSA-mcj4-mphf-j9ff, GHSA-8rc5-4fr6-64pw y GHSA-xcq4-m2r3-cmrj) se corrigieron en versiones anteriores a la 0.77.0. Trivy corre con `--timeout 10m` (el plazo por defecto es de 5 minutos) y el stage de escaneo tiene su propio límite de 20 minutos.

**Caché de la base de vulnerabilidades.** Trivy guarda su base en `practica5/ci/cache/trivy`, dentro del workspace del pod. La comparten los servicios de una misma ejecución, así que la base solo se descarga una vez por build, pero cada ejecución nueva empieza de cero. Según el ensayo de imágenes de la plataforma ([evidencias/ensayo-imagenes-20261221.md](evidencias/ensayo-imagenes-20261221.md)), un escaneo de Pagos tarda unos 35 segundos con la descarga, y el de Inventario más de 2 minutos, porque además baja la base de Java. No se usa un volumen persistente por dos razones: sumaría un recurso de la plataforma que, si falla, deja el pod sin arrancar, y dos agentes a la vez terminarían compartiendo la misma caché.

**El resultado del escaneo puede cambiar sin tocar el código.** Trivy compara la imagen con una base de vulnerabilidades que se actualiza todos los días. Una imagen que ayer pasaba puede fallar hoy con el mismo commit: en el ensayo de la plataforma, Inventario pasó de 0 a 1 CRITICAL en un jar con la misma versión de Tomcat entre las 01:44 y las 02:16 UTC del 22/12. Por eso conviene correr el pipeline completo la víspera de la calificación y otra vez la mañana de ese día.

## 6. Entrega

[desplegar.sh](../ci/scripts/desplegar.sh) hace, en este orden:

1. Comprueba que el ambiente sea `staging` o `produccion` y que el kubeconfig no apunte a `127.0.0.1` ni `localhost`; si apunta, falla con un mensaje claro, porque desde el pod solo sirve la dirección interna del API.
2. Vuelve a preguntar al registro por el digest del tag y lo compara con el escaneado.
3. `helm lint --strict` y `helm template` del release exacto, con el mismo tag, repositorio y digest.
4. Lee la revisión actual con `helm history -o json`. Si el release no existe es una primera instalación; cualquier otro error (permisos, red) detiene el despliegue en lugar de tomarse como primera instalación. La revisión sana es la más alta en estado `deployed`; el parseo no depende del orden de los campos ni de los espacios.
5. Despliega:

```bash
helm upgrade --install <servicio> practica5/helm/ticketera-servicio -n <ambiente> \
  -f practica5/helm/valores/<servicio>/comun.yaml \
  -f practica5/helm/valores/<servicio>/values-<ambiente>.yaml \
  --set-string imagen.repositorio=<registro>/ticketera-<servicio> \
  --set-string imagen.tag=<tag> --set-string imagen.digest=sha256:<digest> \
  --description "commit <tag>" --atomic --wait --timeout 5m
```

El tag va siempre con `--set-string`, porque con `--set` un hash de solo dígitos se convierte en número y el chart lo rechaza. `--wait` espera que el Deployment esté listo y `--atomic` revierte solo si eso no pasa. Con Helm 4, `--atomic` es un alias de `--rollback-on-failure` y avisa que está en desuso; se deja tal cual y funciona igual. El pipeline no usa `kubectl`.

6. **Smoke.** [smoke.sh](../ci/scripts/smoke.sh) llama con grpcurl a `grpc.health.v1.Health/Check` de `<servicio>.<ambiente>.svc.cluster.local:9090`, con el `health.proto` de `ci/proto`, y reintenta de forma acotada (12 intentos, 5 s). Solo cuenta como éxito si la respuesta es `SERVING`. Pagos se consulta con `ticketera.v1.PagosService` e Inventario con `readiness`, que exige PostgreSQL.

## 7. Rollback automático y manual

**Automático.** Si el smoke falla, el Jenkinsfile corre [rollback.sh](../ci/scripts/rollback.sh):

| Situación | Acción |
|---|---|
| había una revisión sana antes del upgrade | `helm rollback <servicio> <revisión> -n <ambiente> --wait`, se repite el smoke y el build termina en FAILURE igual |
| era una primera instalación | `helm uninstall <servicio> -n <ambiente> --wait` para dejar el ambiente limpio, sin hablar de rollback; el build termina en FAILURE |

Si lo que falla es el propio `helm upgrade`, `--atomic` ya revirtió y el build termina en FAILURE sin pasos extra.

**Manual.** Con el kubeconfig de administrador:

```bash
helm history pagos -n produccion
helm rollback pagos <revisión> -n produccion --wait
```

`helm history` muestra qué commit trae cada revisión (la descripción es `commit <tag>`). `helm rollback` no borra la revisión mala: crea una nueva con el contenido de la elegida. Hay que elegir una revisión que haya estado `deployed` o `superseded`, no una `failed`. El script hace lo mismo y elige solo la última sana anterior a la activa:

```bash
sh practica5/ci/scripts/rollback.sh manual pagos produccion
sh practica5/ci/scripts/rollback.sh manual pagos produccion 3
```

## 8. Límites de `--atomic`

- Cubre la espera del upgrade, no el smoke que viene después: cuando el smoke falla, el release ya quedó `deployed`, y por eso el pipeline hace su propio rollback.
- No deshace datos. Las migraciones de Inventario (initContainer `migrar`) y las de Pagos (al arrancar) no se revierten con `helm rollback`; una migración que no sea compatible hacia atrás hay que tratarla aparte.
- El rollback lo hace el cliente de Helm. Si el pod agente muere en pleno `helm upgrade`, nadie revierte: el release queda en `pending-upgrade` y el siguiente intento falla con `another operation (install/upgrade/rollback) is in progress`. Se destraba con `helm rollback <servicio> <revisión sana> -n <ambiente> --wait`.
- Con `maxUnavailable: 0` en el chart, si un pod nuevo no llega a estar listo, los viejos siguen atendiendo mientras tanto.

## 9. Credenciales y permisos

| ID en Jenkins | Tipo | Dónde se usa |
|---|---|---|
| `registro-imagenes` | usuario y token | `construir-imagen.sh` (consulta y Kaniko), `escanear-imagen.sh` y la comprobación previa de `desplegar.sh` |
| `kubeconfig-despliegue` | archivo | `desplegar.sh` y `rollback.sh`, en la variable `KUBECONFIG` |
| `github-lectura` | usuario y token | solo el Multibranch, no el pipeline |

- Las credenciales se usan siempre con `withCredentials`, con `sh` de comilla simple y sin `set -x`. Jenkins enmascara sus valores en el log. Kaniko recibe el archivo de autenticación en una carpeta temporal que se borra al terminar; Trivy las recibe por variables de entorno; curl por la entrada estándar. Nunca van por `--set` ni por argumentos visibles.
- El archivo del kubeconfig lo borra Jenkins al salir de `withCredentials`. El token de `jenkins-despliegue` dura 30 días; si vence, el despliegue falla con un error de autorización y hay que volver a generar la credencial.
- `jenkins-despliegue` solo tiene permisos sobre `staging` y `produccion` (Deployments, Services, ConfigMaps, PodDisruptionBudgets y los Secrets donde Helm guarda sus revisiones). Puede hacer `helm rollback` y `helm uninstall` ahí, y nada más.
- Los paquetes de GHCR nacen privados. Para que los pods de `staging` y `produccion` puedan descargar la imagen, hay que ponerlos públicos después del primer push o definir un `imagePullSecret` en el chart.

## 10. Prerrequisitos

- El clúster, los tres namespaces, el RBAC y Jenkins con JCasC (plataforma). Ver [plataforma.md](plataforma.md).
- **La base de datos de cada ambiente.** El release `base-datos` de cada namespace y los Secrets `inventario-bd` y `pagos-bd` los crea la plataforma con `scripts/preparar-ambientes.sh`. El pipeline no despliega ni toca la base; si no está, el pod nuevo no llega a estar listo y el despliegue falla.
- Las credenciales `registro-imagenes` y `kubeconfig-despliegue` cargadas.
- Las fuentes de cada servicio en las rutas del mapa, con sus pruebas y su Dockerfile.

## 11. Fallas comunes

| Falla | Síntoma | Diagnóstico | Recuperación |
|---|---|---|---|
| Credencial borrada | `Could not find credentials entry with ID 'registro-imagenes'` (o `kubeconfig-despliegue`) en la etapa que la usa | Manage Jenkins > Credentials: falta el ID | `scripts/cargar-credenciales.sh --recargar` la vuelve a crear desde el Secret; luego se repite el build |
| Pod agente eliminado | el build termina `ABORTED` con `Agent ... was deleted` | `kubectl -n jenkins get pods` y los eventos; `helm history` dice si el despliegue llegó a empezar | volver a lanzar el build; si murió durante `helm upgrade`, ver la sección 8 |
| Jenkinsfile roto | no arranca el build; el escaneo del Multibranch o el primer paso muestra `WorkflowScript` con el error de sintaxis | el log del escaneo del repositorio | corregir y hacer push (o revertir el commit); las demás ramas no se ven afectadas |
| Tag inexistente | el pod nuevo queda en `ErrImagePull` o `ImagePullBackOff` y `helm` falla por tiempo; `--atomic` vuelve a la revisión anterior | `kubectl -n <ambiente> describe pod`: `failed to resolve reference`; puede ser un paquete privado en GHCR | publicar la imagen o poner el paquete público; repetir el build. El pipeline mismo no despliega un tag que no existe, porque verifica el digest antes |
| Prueba rota | falla la etapa de pruebas, el JUnit del build muestra cuál, y no se construye ninguna imagen | el reporte JUnit y el log del contenedor del lenguaje | corregir la prueba o el código con un commit nuevo |
| Vulnerabilidad crítica | falla la etapa de escaneo con `tiene N vulnerabilidades CRITICAL`; la imagen ya está en el registro pero no se despliega | `trivy-<servicio>.txt` en los artefactos | subir la dependencia o la imagen base a una versión sin la vulnerabilidad y reconstruir con un commit nuevo (otro tag); el tag viejo se queda como está y la imagen que falló sigue publicada, aunque nunca se despliega. No se baja la severidad que se revisa ni se ignoran vulnerabilidades sin corrección |
| Smoke fallido | el build termina en FAILURE tras el despliegue; en el log, `no obtuvo SERVING` | `kubectl -n <ambiente> logs deploy/<servicio>`, y que la base de datos del ambiente esté arriba | el pipeline ya revirtió; corregir y hacer un commit nuevo |
| Kubeconfig vencido o hacia `127.0.0.1` | `no sirve desde un pod` o error de autorización de Helm | `server:` del kubeconfig en la credencial | regenerar la credencial con `scripts/cargar-credenciales.sh` |
| Release atascado | `another operation (install/upgrade/rollback) is in progress` | `helm status <servicio> -n <ambiente>` muestra `pending-upgrade` | `helm rollback <servicio> <revisión sana> -n <ambiente> --wait` y repetir el build |

## 12. Conclusiones

Separar la lógica en scripts de shell con pruebas propias hizo que casi todo se pueda comprobar sin Jenkins: la detección de cambios con repositorios temporales, el conversor de JUnit, la lectura del historial de Helm y el flujo de despliegue, smoke y rollback con simulaciones. Lo que solo se ve en un Jenkins real es el comportamiento de los plugins, la validación declarativa del Jenkinsfile y el formato exacto de `helm history` en Helm 4.

Los puntos más delicados son tres: que la imagen se publica antes del escaneo, que `--atomic` no cubre el smoke ni los datos, y que las pruebas de integración dependen de que cada servicio sepa usar el PostgreSQL del pod en lugar de levantar su propio contenedor. Los tres están explicados arriba para no sorprender a nadie durante la demostración.
