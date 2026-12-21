# Ensayo de plataforma del 20/12/2026

Ensayo local de T07 a T11 en un clúster kind creado con los scripts de esta carpeta. **No es la evidencia oficial de las demostraciones**: el Jenkinsfile de la práctica todavía no existía, así que

- los servicios se desplegaron con las imágenes públicas de la fase 2 (`ghcr.io/isaacloarca/ticketera-pagos` e `-inventario`, tags `096235512583` y `eaae804353e4`);
- Helm corrió como `jenkins-despliegue`, con el kubeconfig que genera `cargar-credenciales.sh` apuntado a la API desde el equipo;
- el pod agente se probó con un job temporal de Pipeline, borrado al terminar (no forma parte de la entrega);
- los tokens de GitHub y del registro eran valores falsos: sirven para probar que JCasC crea las credenciales, no para leer el repositorio ni publicar.

Horas en UTC (Guatemala = UTC-6). Las salidas están recortadas a las líneas y columnas que importan; ningún valor se cambió.

## Entorno

| Elemento | Versión |
|---|---|
| Docker | 29.10.1 |
| kind | 0.33.0, nodo `kindest/node:v1.36.4` |
| Kubernetes | v1.36.4 |
| Helm | 4.3.3 |
| Chart de Jenkins | 5.15.20, imagen `jenkins/jenkins:2.580.3-jdk25` |
| Memoria libre al empezar | 7647 MiB |

## T07: clúster y Jenkins

```console
$ scripts/crear-cluster.sh            # 22:44, 27 s
Creating cluster "ticketera-p5" ...
node/ticketera-p5-control-plane condition met
namespace/jenkins created
namespace/staging created
namespace/produccion created
serviceaccount/jenkins-despliegue created
role.rbac.authorization.k8s.io/despliegue-helm created
rolebinding.rbac.authorization.k8s.io/jenkins-despliegue created
role.rbac.authorization.k8s.io/despliegue-helm created
rolebinding.rbac.authorization.k8s.io/jenkins-despliegue created
NAME                         STATUS   ROLES           VERSION
ticketera-p5-control-plane   Ready    control-plane   v1.36.4

$ scripts/instalar-jenkins.sh         # 22:45, 1 min 37 s
NAME            READY   STATUS    RESTARTS   AGE
pod/jenkins-0   2/2     Running   0          96s
NAME                    TYPE        CLUSTER-IP      PORT(S)
service/jenkins         NodePort    10.96.65.62     8080:30880/TCP
service/jenkins-agent   ClusterIP   10.96.124.185   50000/TCP
```

Log del controller: `Jenkins is fully up and running` a las 22:47:22, sin errores `SEVERE`.

## T08: credenciales, permisos y pod agente

Credenciales creadas por JCasC (API de Jenkins, sin valores):

```json
{"id":"github-lectura","typeName":"Username with password"}
{"id":"registro-imagenes","typeName":"Username with password"}
{"id":"kubeconfig-despliegue","typeName":"Secret file"}
```

El token de `jenkins-despliegue` es de la API TokenRequest: `sub` = `system:serviceaccount:jenkins:jenkins-despliegue`, emitido 2026-12-20 22:45:37, vence 2027-01-19 22:45:37.

El Multibranch `ticketera-p5` existe. Su escaneo falló, como se esperaba con un token falso:

```text
> git ls-remote --symref -- https://github.com/IsaacLoarca/SA_PRACTICAS_GRUPO23.git
stderr: remote: Invalid username or token. Password authentication is not supported for Git operations.
```

`scripts/verificar-permisos.sh`: 50 de 50 permisos como se esperaba (`Todos los permisos son los esperados`, código 0).

Pod agente creado por el plugin de Kubernetes (job temporal, build 2, 8,7 s, `SUCCESS`):

```console
+ ls /var/run/secrets/kubernetes.io/serviceaccount
ls: /var/run/secrets/kubernetes.io/serviceaccount: No such file or directory
sin token montado en el pod agente
Masking supported pattern matches of $KUBECONFIG
+ helm list -n staging
NAME        NAMESPACE  REVISION  STATUS    CHART
base-datos  staging    1         deployed  base-datos-1.0.0
inventario  staging    1         deployed  ticketera-servicio-1.0.0
pagos       staging    1         deployed  ticketera-servicio-1.0.0
+ helm list -n default
Error: list: failed to list: secrets is forbidden: User "system:serviceaccount:jenkins:jenkins-despliegue" cannot list resource "secrets" in API group "" in the namespace "default"
default denegado, como se esperaba
+ grpcurl -plaintext -proto health.proto -d '{"service":"ticketera.v1.PagosService"}' pagos.staging.svc.cluster.local:9090 grpc.health.v1.Health/Check
{ "status": "SERVING" }
+ grpcurl -plaintext -proto health.proto -d '{"service":"readiness"}' inventario.staging.svc.cluster.local:9090 grpc.health.v1.Health/Check
{ "status": "SERVING" }
Finished: SUCCESS
```

El build 1 falló antes: el contenedor de grpcurl corría con otro usuario y no podía escribir en el workspace (`touch: ... Permission denied`). Se corrigió con `runAsUser: 1000`, el usuario de jnlp; está en [acuerdos.md](../acuerdos.md#4-jenkins-y-agentes).

## T09: bases de datos y despliegue

```console
$ scripts/preparar-ambientes.sh       # 22:45, 45 s
Ambiente staging
  staging/postgres-admin creado
  staging/inventario-bd creado
  staging/pagos-bd creado
STATUS: deployed
Ambiente produccion
  ...
```

Log de PostgreSQL en staging: `CREATE ROLE`, `CREATE DATABASE` y `CREATE SCHEMA` dos veces. Bases y dueños: `inventario|inventario`, `pagos|pagos`; esquema `inventario` con dueño `inventario`.

| Release | Namespace | Revisión | Duración con `--atomic --wait` |
|---|---|---|---|
| pagos | staging | 1 | 17 s |
| inventario | staging | 1 | 36 s |
| pagos | produccion | 1 | 16 s |
| inventario | produccion | 1 | 25 s |

```console
$ kubectl get pods,pdb -n produccion
pod/inventario-5b84789ffb-9dfrc   1/1     Running
pod/inventario-5b84789ffb-mnkcj   1/1     Running
pod/pagos-6bffff8d77-7llt8        1/1     Running
pod/pagos-6bffff8d77-tz5ll        1/1     Running
pod/postgres-0                    1/1     Running
poddisruptionbudget.policy/inventario   1   N/A   1
poddisruptionbudget.policy/pagos        1   N/A   1
```

## T10: tráfico durante las pruebas

Un pod en `jenkins` llamó a `ticketera.v1.PagosService/ConsultarPago` de `pagos.produccion` cada 0,2 s, de 22:56:51 a 23:08:12, con una orden que no existe: una consulta real a la base que responde `NotFound`. **3194 llamadas, 3194 respondidas**, a pesar de todas las fallas de abajo.

### Readiness que nunca pasa: rollback automático

```console
$ helm upgrade --install pagos ... -n produccion --set salud.servicioReadiness=ticketera.v1.NoExiste --atomic --wait --timeout 90s
# a los 30 s:
pagos-6bffff8d77-7llt8   1/1     Running
pagos-6bffff8d77-tz5ll   1/1     Running
pagos-7bb94795c-2tg58    0/1     Running
Readiness probe failed: error: health rpc probe failed: rpc error: code = NotFound desc = unknown service
# a los 91 s:
Error: UPGRADE FAILED: release pagos failed, and has been rolled back due to rollback-on-failure being set: resource Deployment/produccion/pagos not ready. status: InProgress, message: Updated: 1/2

$ helm history pagos -n produccion
1   superseded  Install complete
2   failed      Upgrade "pagos" failed: resource Deployment/produccion/pagos not ready...
3   deployed    Rollback to 1
```

| Esperado | Observado |
|---|---|
| El pod nuevo no recibe tráfico y las dos réplicas viejas siguen | Mismos dos pods antes y después; el nuevo fue borrado (`Scaled down replica set pagos-7bb94795c from 1 to 0`) |
| Helm vuelve solo a la revisión anterior | Revisión 3 `Rollback to 1` |
| Producción sigue respondiendo | 478 de 478 llamadas entre el inicio del upgrade y 10 s después del rollback |

### Rollback manual

```console
$ helm upgrade --install pagos ... --set-string imagen.tag=eaae804353e4 --atomic --wait   # revisión 4
ghcr.io/isaacloarca/ticketera-pagos:eaae804353e4
$ helm rollback pagos 3 -n produccion --wait
Rollback was a success! Happy Helming!
4   superseded  Upgrade complete
5   deployed    Rollback to 3
ghcr.io/isaacloarca/ticketera-pagos:096235512583
```

295 de 295 llamadas respondidas durante el upgrade y el rollback.

## T11: fallas de la calificación

### Tag inexistente (upgrade manual sin `--atomic`)

```console
$ helm upgrade pagos ... -n produccion --set-string imagen.tag=noexiste       # revisión 6, deployed
pagos-6bffff8d77-bj494   1/1     Running
pagos-6bffff8d77-vsgvw   1/1     Running
pagos-7b8595bcd-grrck    0/1     ErrImagePull
Failed to pull image "ghcr.io/isaacloarca/ticketera-pagos:noexiste": rpc error: code = NotFound desc = failed to pull and unpack image ... failed to resolve reference ...
$ helm rollback pagos 5 -n produccion --wait                                  # revisión 7, Rollback to 5
pagos-7b8595bcd-grrck    0/1     Terminating
```

202 de 202 llamadas respondidas.

### Permisos retirados

```console
$ kubectl -n produccion delete rolebinding jenkins-despliegue
$ helm upgrade --install pagos ... -n produccion        # como jenkins-despliegue
Error: query: failed to query with labels: secrets is forbidden: User "system:serviceaccount:jenkins:jenkins-despliegue" cannot list resource "secrets" in API group "" in the namespace "produccion"
$ kubectl auth can-i list secrets -n produccion --as=system:serviceaccount:jenkins:jenkins-despliegue
no
$ kubectl auth can-i list secrets -n staging --as=system:serviceaccount:jenkins:jenkins-despliegue
yes
$ kubectl get role,rolebinding -n produccion
role.rbac.authorization.k8s.io/despliegue-helm
$ kubectl apply -f infra/rbac/despliegue.yaml
rolebinding.rbac.authorization.k8s.io/jenkins-despliegue created
$ scripts/verificar-permisos.sh
Todos los permisos son los esperados
$ helm upgrade --install pagos ...                       # revisión 8, deployed
```

### Credencial borrada

```console
# se borra kubeconfig-despliegue desde la API de Jenkins
["github-lectura","registro-imagenes"]
build 3: FAILURE
ERROR: Could not find credentials entry with ID 'kubeconfig-despliegue'
$ scripts/cargar-credenciales.sh --recargar
JCasC recargado: credenciales github-lectura, registro-imagenes y kubeconfig-despliegue
["github-lectura","registro-imagenes","kubeconfig-despliegue"]
build 4: SUCCESS
```

### Pod agente eliminado a mitad de una ejecución

```console
$ kubectl -n jenkins delete pod/ensayo-plataforma-5-ffg3z-h9hf4-3pnx4
build 5: ABORTED (38,8 s)
Agent ensayo-plataforma-5-ffg3z-h9hf4-3pnx4 was deleted; cancelling node body
Agent was removed
```

### Cliente Helm interrumpido durante `--atomic`

Se detuvo el contenedor de Helm 12 s después de empezar un upgrade con readiness rota, como si el pod agente muriera en plena etapa de despliegue:

```console
$ helm status pagos -n staging
STATUS: pending-upgrade
REVISION: 2
$ helm upgrade pagos ...
Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress
$ helm rollback pagos 1 -n staging --wait
Rollback was a success! Happy Helming!
1   superseded       commit 096235512583
2   pending-upgrade  Preparing upgrade
3   deployed         Rollback to 1
```

`--atomic` no revirtió nada: el rollback lo hace el cliente Helm, y el cliente había muerto.

### Limpieza de una primera instalación

```console
$ helm uninstall pagos -n staging --wait               # como jenkins-despliegue
release "pagos" uninstalled
No resources found in staging namespace.
$ helm upgrade --install pagos ... --description "commit 096235512583" --atomic --wait
1   deployed   commit 096235512583
```

## Calidad de los charts (sin clúster)

```console
$ scripts/revisar-chart.sh 096235512583
PASA   inventario en staging: lint y template
PASA   inventario en produccion: lint y template
PASA   pagos en staging: lint y template
PASA   pagos en produccion: lint y template
PASA   base-datos: lint y template
PASA   rechaza latest, un tag sin --set-string y la falta de tag
Summary: 17 resources found in 5 files - Valid: 17, Invalid: 0, Errors: 0, Skipped: 0
```
