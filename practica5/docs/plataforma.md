# Práctica 5: plataforma

Clúster local, Jenkins en Kubernetes, permisos y charts de Helm de los dos servicios (tareas T07 a T12). Los acuerdos con el pipeline y los servicios están en [acuerdos.md](acuerdos.md); las fallas y su recuperación, en [runbook-plataforma.md](runbook-plataforma.md).

## Contenido

1. [Qué se instala](#1-qué-se-instala)
2. [Requisitos](#2-requisitos)
3. [Instalación paso a paso](#3-instalación-paso-a-paso)
4. [Permisos](#4-permisos)
5. [Chart de los servicios](#5-chart-de-los-servicios)
6. [Despliegue y rollback manual](#6-despliegue-y-rollback-manual)
7. [Archivos](#7-archivos)

## 1. Qué se instala

![Diagrama de despliegue](diagramas/despliegue.png)

Fuente editable: [diagramas/despliegue.drawio](diagramas/despliegue.drawio).

| Namespace | Contenido | Pod Security |
|---|---|---|
| `jenkins` | Controller de Jenkins (chart oficial), pods agente efímeros, Secrets `jenkins-admin` y `jenkins-credenciales`, ServiceAccounts `jenkins`, `jenkins-agente` y `jenkins-despliegue` | baseline |
| `staging` | Releases `inventario` y `pagos` (1 réplica cada uno) y `base-datos` | restricted |
| `produccion` | Releases `inventario` y `pagos` (2 réplicas y PodDisruptionBudget) y `base-datos` | restricted |

- Un solo nodo de kind: Jenkins, el agente y los dos ambientes caben en él, y cada nodo extra cuesta memoria.
- Jenkins queda en `http://localhost:30880` y solo escucha en la interfaz local; no se publica a la red ni a internet. Por eso el Multibranch revisa el repositorio cada minuto en lugar de recibir webhooks.
- Las imágenes se descargan del registro público; los pods de los servicios no necesitan credenciales para eso.

## 2. Requisitos

| Herramienta | Versión probada |
|---|---|
| Docker | 29 |
| kind | 0.33.0 (imagen de nodo `kindest/node:v1.36.4`, fijada por digest) |
| kubectl | 1.35 o 1.36 |
| Helm | 4.3.3 |
| Memoria libre | 8 GB recomendados por el enunciado; el ensayo corrió con 7,5 GB libres |

## 3. Instalación paso a paso

Todos los scripts son idempotentes y usan su propio kubeconfig (`~/.kube/ticketera-p5.yaml`). Se corren desde `practica5/`.

```bash
# 1. Clúster, namespaces y RBAC de despliegue
scripts/crear-cluster.sh
export KUBECONFIG=~/.kube/ticketera-p5.yaml

# 2. Credenciales de Jenkins: el archivo vive fuera del repositorio
mkdir -p ~/.config/ticketera-p5 && chmod 700 ~/.config/ticketera-p5
cat > ~/.config/ticketera-p5/credenciales.env <<'EOF'
GITHUB_USUARIO=...
GITHUB_TOKEN=...
REGISTRO_USUARIO=...
REGISTRO_TOKEN=...
EOF
chmod 600 ~/.config/ticketera-p5/credenciales.env
scripts/cargar-credenciales.sh

# 3. Jenkins (el primer arranque descarga los plugins: unos dos minutos)
scripts/instalar-jenkins.sh

# 4. PostgreSQL y Secrets de cada ambiente
scripts/preparar-ambientes.sh

# 5. Comprobaciones
scripts/verificar-permisos.sh      # 50 permisos esperados y negados
scripts/revisar-chart.sh           # helm lint y helm template
```

Contraseña de `admin`: `kubectl -n jenkins get secret jenkins-admin -o jsonpath='{.data.jenkins-admin-password}' | base64 -d`.

Para apagar el equipo sin perder nada: `docker stop ticketera-p5-control-plane`. Para volver: `scripts/crear-cluster.sh`, que arranca el nodo detenido.

### Qué configura Jenkins como código

`infra/jenkins/values.yaml` fija la versión de cada plugin y define con JCasC:

- la nube `kubernetes`: agentes en el namespace `jenkins`, conectados por WebSocket, como máximo 2 a la vez, y borrados al terminar;
- las credenciales `github-lectura`, `registro-imagenes` y `kubeconfig-despliegue`, leídas del Secret `jenkins-credenciales`;
- el Multibranch `ticketera-p5` sobre las ramas `develop` y `main`, que revisa el repositorio cada minuto.

Por la interfaz solo se tocan credenciales y el Multibranch, como pide el enunciado.

## 4. Permisos

| Identidad | Puede | No puede |
|---|---|---|
| `jenkins` (controller) | Crear, borrar y leer pods agente en `jenkins` | Leer Secrets; tocar `staging`, `produccion` o recursos del clúster |
| `jenkins-agente` (pods agente) | Nada | Todo: ni siquiera monta su token |
| `jenkins-despliegue` (Helm) | En `staging` y `produccion`: Deployments, Services, ConfigMaps, PodDisruptionBudgets y los Secrets donde Helm guarda cada revisión; leer pods, logs, ReplicaSets y eventos | Crear pods sueltos, `exec`, `port-forward`, borrar PVC, tocar RBAC, cualquier otro namespace, nodos o namespaces |

`scripts/verificar-permisos.sh` lo comprueba con `kubectl auth can-i --as=system:serviceaccount:jenkins:<cuenta>`.

El token de `jenkins-despliegue` sale de la API TokenRequest con una vigencia de 30 días (`TOKEN_DURACION`); no hay un Secret con un token permanente. Volver a correr `cargar-credenciales.sh` emite otro.

## 5. Chart de los servicios

Un chart común, `helm/ticketera-servicio`, y tres archivos de values por servicio: `comun.yaml` (puertos, salud, base de datos), `values-staging.yaml` y `values-produccion.yaml`.

| Plantilla | Qué hace |
|---|---|
| `deployment.yaml` | RollingUpdate con `maxUnavailable: 0`; sondas gRPC nativas de startup, liveness y readiness; requests y limits; sin root, raíz de solo lectura y sin capabilities; initContainer de migración si el servicio lo pide |
| `service.yaml` | ClusterIP en el puerto 9090 (`<servicio>.<ambiente>.svc.cluster.local`) |
| `configmap.yaml` | Configuración sin secretos; si cambia, los pods se reinician |
| referencia al Secret | `secretKeyRef` hacia `inventario-bd` o `pagos-bd`, que crea `preparar-ambientes.sh`; el chart nunca contiene una contraseña |
| `pdb.yaml` | Solo en producción: siempre queda al menos una réplica |

| Diferencia por ambiente | staging | produccion |
|---|---|---|
| Réplicas | 1 | 2 |
| Pagos: requests y limits de memoria | 32Mi / 96Mi | 64Mi / 128Mi |
| Inventario: requests y limits de memoria | 384Mi / 640Mi | 512Mi / 768Mi |
| Conexiones a la base | 4 | 10 |
| Llamadas simultáneas | 16 | 64 |
| `minReadySeconds` | 0 | 10 |
| PodDisruptionBudget | no | `minAvailable: 1` |

El chart rechaza el tag `latest`, un despliegue sin tag y un tag que Helm convirtió en número.

## 6. Despliegue y rollback manual

El pipeline despliega con el comando de [acuerdos.md](acuerdos.md#5-despliegue-contrato-entre-el-pipeline-y-el-chart). A mano, con el kubeconfig de administrador:

```bash
helm history pagos -n produccion                    # revisiones, estado y commit de cada una
helm get values pagos -n produccion                 # valores de la revisión actual (tag incluido)
helm rollback pagos <revisión> -n produccion --wait # vuelve a esa revisión y crea una nueva
kubectl -n produccion rollout status deploy/pagos
```

`helm rollback` no borra la revisión mala: crea una nueva con el contenido de la anterior, así que el historial muestra qué pasó.

## 7. Archivos

| Archivo | Tarea |
|---|---|
| `infra/kind.yaml`, `infra/namespaces.yaml` | T07 |
| `infra/jenkins/values.yaml` | T07, T08 |
| `infra/rbac/despliegue.yaml` | T08 |
| `scripts/crear-cluster.sh`, `scripts/instalar-jenkins.sh` | T07 |
| `scripts/cargar-credenciales.sh`, `scripts/verificar-permisos.sh` | T08 |
| `helm/ticketera-servicio/`, `helm/valores/`, `helm/base-datos/`, `scripts/preparar-ambientes.sh` | T09 |
| `scripts/revisar-chart.sh` | T09, T10 |
| `docs/runbook-plataforma.md`, `docs/evidencias/ensayo-plataforma-20261220.md` | T10, T11 |
| `docs/evidencias/ensayo-imagenes-20261221.md` (Kaniko y Trivy en el namespace `jenkins`; Inventario con la base Debian 13) | T08 |
| `docs/diagramas/despliegue.drawio` y `.png` | T12 |
