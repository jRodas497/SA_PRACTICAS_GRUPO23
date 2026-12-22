# Práctica 5: acuerdos de integración (H0)

Contrato entre los tres paquetes de la práctica: CI/CD (integrante 1), plataforma (integrante 2) y aplicación (integrante 3). La columna **Estado** dice si algo ya existe en el repositorio o si es una propuesta que se cierra en el H0. Los cambios a este archivo van por Pull Request y los revisan los dueños afectados.

## 1. Servicios

| Servicio | Lenguaje | Puerto gRPC | Salud: liveness | Salud: readiness | Dependencias en el clúster | Estado |
|---|---|---|---|---|---|---|
| Inventario | Java 21, Spring Boot | 9090 | `liveness` | `readiness` (exige PostgreSQL) | PostgreSQL `postgres:5432`, base y esquema `inventario` | Propuesta (integrante 3) |
| Pagos | Go | 9090 | `""` (servidor completo) | `ticketera.v1.PagosService` (exige PostgreSQL) | PostgreSQL `postgres:5432`, base `pagos` | Propuesta (integrante 3) |

- Ambos vienen de la fase 2 del proyecto, sin cambiar su lógica. Kafka no hace falta para que arranquen ni para su salud.
- Inventario no migra al arrancar: el chart corre `migrar` en un initContainer con la misma imagen. El esquema `inventario` lo crea el chart `base-datos`.
- Pagos no publica reflexión gRPC: grpcurl necesita `health.proto` (ver la sección 5).

## 2. Clúster y namespaces (integrante 2)

| Elemento | Valor | Estado |
|---|---|---|
| Clúster | kind `ticketera-p5`, un nodo, Kubernetes 1.36.4 (`infra/kind.yaml`) | Hecho |
| Kubeconfig | `~/.kube/ticketera-p5.yaml`; los scripts exigen el contexto `kind-ticketera-p5` | Hecho |
| Namespaces | `jenkins` (Pod Security baseline), `staging` y `produccion` (restricted) | Hecho |
| Jenkins | chart oficial 5.15.20 (Jenkins 2.580.3) en `jenkins`; `http://localhost:30880`, solo en la interfaz local | Hecho |
| Bases de datos | un PostgreSQL 17 por ambiente (`helm/base-datos`), release `base-datos`, Service `postgres` | Hecho |

## 3. Identidades y credenciales (integrante 2)

| Identidad (ServiceAccount en `jenkins`) | Para qué | Permisos |
|---|---|---|
| `jenkins` | Controller | Role del chart en `jenkins`: crear y borrar pods agente, sus logs y exec; leer ConfigMaps de JCasC. Sin Secrets ni ClusterRole |
| `jenkins-agente` | Pods agente | Ninguno; su token no se monta |
| `jenkins-despliegue` | Helm desde el pipeline | Role `despliegue-helm` solo en `staging` y `produccion` (`infra/rbac/despliegue.yaml`) |

| ID en Jenkins Credentials | Tipo | Contenido | Quién lo crea |
|---|---|---|---|
| `github-lectura` | Username with password | Token de solo lectura del repositorio privado | Dueño del repositorio |
| `registro-imagenes` | Username with password | Cuenta y token del registro con permiso para publicar paquetes | Dueño de la cuenta del registro |
| `kubeconfig-despliegue` | Secret file | Kubeconfig de `jenkins-despliegue`, token con vigencia de 30 días | `scripts/cargar-credenciales.sh` |

Las tres las crea JCasC desde el Secret `jenkins/jenkins-credenciales`; ninguna está en el repositorio.

## 4. Jenkins y agentes

| Tema | Acuerdo | Estado |
|---|---|---|
| Multibranch | Job `ticketera-p5`, fuente Git `IsaacLoarca/SA_PRACTICAS_GRUPO23`, ramas `develop` y `main`, script `practica5/Jenkinsfile` | Hecho en JCasC; a confirmar con integrante 1 |
| Disparo | Escaneo del repositorio cada minuto (polling); no se expone Jenkins, así que no hay webhook | Hecho |
| Pods agente | `serviceAccountName: jenkins-agente`, `automountServiceAccountToken: false`, requests y limits en cada contenedor | Propuesta (integrante 1) |
| Usuario de los contenedores | jnlp corre como uid 1000 y el workspace es suyo: un contenedor sin root (por ejemplo grpcurl) va con `runAsUser: 1000` o no puede escribir en el workspace | Comprobado en el ensayo |
| Kaniko | `ghcr.io/osscontainertools/kaniko:v1.29.3-debug`, fijada por digest. El proyecto original de Google está archivado. La variante `-debug` trae el shell que necesitan los pasos `sh`. Corre como root sin `privileged`, y baseline lo admite; hostPath y el socket de Docker los rechaza el namespace. En kind necesita `--ignore-path=/product_uuid --ignore-path=/product_name` | Comprobado en el ensayo del 21/12; integrante 1 decide |
| Agentes simultáneos | Máximo 2 (`containerCap`), por la memoria del equipo de la calificación. Durante una construcción de Inventario el nodo llegó a 1,94 GiB; con otro clúster encendido, el equipo se quedó sin memoria | Hecho |

## 5. Despliegue (contrato entre el pipeline y el chart)

Lint y template de los dos servicios en los dos ambientes (también rechaza `latest` y un tag que no sea texto):

```bash
practica5/scripts/revisar-chart.sh "$TAG"
```

Despliegue de un servicio (`SERVICIO` = `inventario` o `pagos`, `AMBIENTE` = `staging` o `produccion`):

```bash
helm upgrade --install "$SERVICIO" practica5/helm/ticketera-servicio -n "$AMBIENTE" \
  -f "practica5/helm/valores/$SERVICIO/comun.yaml" \
  -f "practica5/helm/valores/$SERVICIO/values-$AMBIENTE.yaml" \
  --set-string imagen.tag="$TAG" \
  --description "commit $TAG" \
  --atomic --wait --timeout 5m
```

| Regla | Por qué |
|---|---|
| El tag va con `--set-string` | Con `--set`, un hash de solo dígitos que no empieza con 0 se vuelve número; el chart lo rechaza |
| `--description "commit $TAG"` | `helm history` muestra qué commit trae cada revisión, y el rollback manual sabe a cuál volver |
| `imagen.digest` (opcional, `--set-string imagen.digest=sha256:...`) | Despliega exactamente la imagen que pasó Trivy |
| Helm 4 (imagen `alpine/helm:4.3.3`) | `--atomic` sigue funcionando como alias de `--rollback-on-failure` (avisa que está en desuso); `--wait` espera con kstatus |
| Kubeconfig con `withCredentials([file(credentialsId: 'kubeconfig-despliegue', variable: 'KUBECONFIG')])` | Jenkins enmascara la ruta en el log |
| El pipeline nunca usa `kubectl apply` | El enunciado deja en cero el rubro si se despliega sin Helm |

Smoke test desde el pod agente, con el `health.proto` estándar de gRPC en el repositorio (ruta a definir por integrante 1):

```bash
grpcurl -plaintext -proto health.proto -d '{"service":"ticketera.v1.PagosService"}' \
  pagos.staging.svc.cluster.local:9090 grpc.health.v1.Health/Check     # espera "SERVING"
grpcurl -plaintext -proto health.proto -d '{"service":"readiness"}' \
  inventario.staging.svc.cluster.local:9090 grpc.health.v1.Health/Check
```

Si el smoke falla después de un upgrade, `--atomic` ya no actúa (el release quedó `deployed`): el pipeline vuelve a la revisión sana anterior con `helm rollback "$SERVICIO" <revisión> -n "$AMBIENTE" --wait`. En una primera instalación no hay revisión anterior: se limpia con `helm uninstall`. `jenkins-despliegue` tiene permiso para las dos cosas.

## 6. Imágenes

| Tema | Acuerdo | Estado |
|---|---|---|
| Nombre | `<registro>/ticketera-inventario` y `<registro>/ticketera-pagos` | Propuesta |
| Registro | Mientras no esté el pipeline, los values usan las imágenes públicas de la fase 2 (`ghcr.io/isaacloarca/ticketera-*`) para probar el chart | Propuesta (integrante 1 decide el de la práctica 5) |
| Tag | Hash corto del commit; nunca `latest` (el chart lo rechaza) | Hecho en el chart |
| Dockerfile | Los de la fase 2 se construyen con Kaniko sin cambios: Kaniko acepta sus `RUN --mount=type=cache` y su `Dockerfile.dockerignore` | Comprobado en el ensayo del 21/12 |
| Escaneo | Trivy 0.77.0 con `--severity CRITICAL --exit-code 1`. Pagos pasa. Inventario no pasa por dos causas. La primera son dos CRITICAL en su base distroless Debian 12, una sin corrección: `gcr.io/distroless/java21-debian13:nonroot` no tiene ninguna, y con esa base Inventario migra, arranca y pasa la readiness. La segunda es `tomcat-embed-core` 11.0.27, que trae Spring Boot 4.2.0 (CVE-2026-118028); Spring Boot 4.2.1 trae Tomcat 11.0.30 | Base Debian 13 comprobada; Spring Boot 4.2.1 sin comprobar. Propuesta: integrante 3 cambia las dos cosas, e integrante 1 fija la versión de Trivy |
| Base de datos de Trivy | Cambia todos los días: con la misma versión de Tomcat, Inventario daba 0 CRITICAL en jar a las 01:44 UTC del 22/12 y 1 a las 02:16. Sin caché, cada build la descarga: unos 35 s en Pagos y más de 2 min extra en Inventario por la base Java | Propuesta (integrante 1): caché compartida para la base, y correr el pipeline completo la víspera y la mañana de la calificación |

## 7. Pendientes del H0

- Integrante 3: carpetas de los servicios, comandos de build y pruebas, rutas de los reportes JUnit y de los Dockerfiles. En Inventario: base `java21-debian13:nonroot` y Spring Boot 4.2.1. Comprobar que compila y que pasa Trivy.
- Integrante 1: registro de la práctica 5, ruta de `health.proto`, plantilla del pod agente, versiones de Kaniko y Trivy, caché de la base de datos de Trivy y manejo de ramas distintas de `develop` y `main`.
- Todos: quién crea los tokens de `github-lectura` y `registro-imagenes`, y qué equipo corre el clúster el día de la calificación.

Resultados de Kaniko, Trivy y la base Debian 13: [evidencias/ensayo-imagenes-20261221.md](evidencias/ensayo-imagenes-20261221.md).
