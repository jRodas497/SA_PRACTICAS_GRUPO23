# Práctica 5: runbook de plataforma

Diagnóstico y corrección de las fallas de la calificación que tocan la plataforma. Cada caso se ensayó en el clúster local el 20/12/2026; la salida real está en [evidencias/ensayo-plataforma-20261220.md](evidencias/ensayo-plataforma-20261220.md).

Antes de empezar: `export KUBECONFIG=~/.kube/ticketera-p5.yaml` y `cd practica5`.

## Permisos retirados a la ServiceAccount

| | |
|---|---|
| Síntoma | La etapa de despliegue falla con `secrets is forbidden: User "system:serviceaccount:jenkins:jenkins-despliegue" cannot list resource "secrets" ... in the namespace "produccion"`. Helm lee primero sus revisiones, que guarda en Secrets: por eso el primer error habla de Secrets aunque el chart no cree ninguno |
| Diagnóstico | `kubectl auth can-i list secrets -n produccion --as=system:serviceaccount:jenkins:jenkins-despliegue` responde `no`, y en `staging` `yes`. `kubectl get role,rolebinding -n produccion` muestra qué falta: el Role, el RoleBinding o una regla editada (`kubectl get role despliegue-helm -n produccion -o yaml`) |
| Corrección | `kubectl apply -f infra/rbac/despliegue.yaml` (lo hace un administrador desde Git, no el pipeline) y `scripts/verificar-permisos.sh`. Luego se repite el build |
| Comprobado | La SA no puede recrear su propio permiso: `create rolebindings` es uno de los permisos negados |

## Tag de imagen inexistente

| | |
|---|---|
| Síntoma con el pipeline | `helm upgrade --atomic --wait` falla por tiempo: el pod nuevo queda en `ErrImagePull` / `ImagePullBackOff`, Helm revierte solo y el historial muestra la revisión `failed` y luego `Rollback to N` |
| Síntoma con un `helm upgrade` manual sin `--wait` | El release queda `deployed`, pero el pod nuevo nunca arranca. Con `maxUnavailable: 0` las réplicas viejas siguen atendiendo: en el ensayo, 202 de 202 llamadas respondidas |
| Diagnóstico | `kubectl -n produccion get pods` (un pod en `ImagePullBackOff`), `kubectl -n produccion describe pod <pod>` o los eventos: `Failed to pull image "...:noexiste": ... not found`. `helm get values pagos -n produccion` muestra el tag pedido y `helm history pagos -n produccion` cuál fue la última revisión sana |
| Corrección | `helm rollback pagos <última revisión sana> -n produccion --wait`, o corregir el tag en los values y volver a desplegar. Si el tag estaba en un archivo de values, se corrige con un commit para que el siguiente build no lo repita |
| Ojo | El pipeline pasa `--set-string imagen.tag=<commit>`, que tiene prioridad sobre un tag escrito en un archivo de values. Un tag inexistente en los values afecta a un `helm upgrade` manual con ese archivo |

## Readiness que nunca pasa (rollback automático)

| | |
|---|---|
| Síntoma | El build espera hasta el `--timeout` y falla con `resource Deployment/produccion/<servicio> not ready. status: InProgress`; `helm history` muestra la revisión `failed` y una nueva `Rollback to N` |
| Diagnóstico | Eventos `Unhealthy`: `Readiness probe failed: ... rpc error: code = NotFound desc = unknown service` (servicio de salud mal nombrado) o `NOT_SERVING` (la aplicación no está lista, por ejemplo sin base) |
| Por qué producción sigue respondiendo | `maxUnavailable: 0`: el Deployment crea un pod nuevo de más y solo retira uno viejo cuando el nuevo está listo. Si nunca lo está, las dos réplicas viejas no se tocan. En el ensayo, 478 de 478 llamadas respondidas durante los 91 s del despliegue fallido |
| Corrección | Ninguna en el clúster: `--atomic` ya volvió a la revisión anterior. Se corrige el código o los values y se hace otro commit |

## Credencial de Jenkins borrada (apoyo a CI/CD)

| | |
|---|---|
| Síntoma | El build falla en el paso que la usa: `ERROR: Could not find credentials entry with ID 'kubeconfig-despliegue'` (o `registro-imagenes`, `github-lectura`). Sin `github-lectura`, el escaneo del Multibranch falla al hacer `git ls-remote` |
| Diagnóstico | Manage Jenkins > Credentials: falta el ID. El valor no se imprime nunca: basta comparar el ID con el que usa el Jenkinsfile |
| Corrección | `scripts/cargar-credenciales.sh --recargar`: JCasC vuelve a crear las tres desde el Secret `jenkins-credenciales`, sin que nadie copie el token. Equivale a Manage Jenkins > Configuration as Code > Reload existing configuration. Si el Secret también se perdió, `scripts/cargar-credenciales.sh` con el archivo de credenciales |

## Pod agente eliminado a mitad de una ejecución (apoyo a CI/CD)

| | |
|---|---|
| Síntoma | El build termina `ABORTED`: `Agent <pod> was deleted; cancelling node body` y `Agent was removed` |
| Diagnóstico | `kubectl -n jenkins get pods` (el pod ya no está), `kubectl -n jenkins get events` y el log del controller (`kubectl -n jenkins logs jenkins-0 -c jenkins`). `helm history <servicio> -n <ambiente>` confirma si el despliegue llegó a empezar |
| Corrección | Volver a lanzar el build: el plugin crea otro pod |
| Si murió durante `helm upgrade --atomic` | El rollback de `--atomic` lo hace el cliente Helm, que murió con el pod: no hay vuelta atrás automática. `helm status` muestra `pending-upgrade` y el build siguiente falla con `another operation (install/upgrade/rollback) is in progress`. Se destraba con `helm rollback <servicio> <revisión sana> -n <ambiente> --wait` y luego se repite el build (ensayado) |
