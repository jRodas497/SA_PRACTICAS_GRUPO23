# Mapa de componentes

Dónde corre cada pieza del clúster, quién la mantiene en marcha y con qué comando se verifica.

## Tabla

Los comandos con `kubectl` se corren en `cp` con el usuario normal. Los de `systemctl` y `crictl`, en el nodo que se
quiere revisar.

| Componente | Nodo | Forma en que corre | Definido en | Para qué sirve | Verificación |
|---|---|---|---|---|---|
| etcd | `cp` | Pod estático | `/etc/kubernetes/manifests/etcd.yaml` | Guarda el estado del clúster. Solo el API server habla con él | `kubectl -n kube-system get pod etcd-cp` |
| kube-apiserver | `cp` | Pod estático | `/etc/kubernetes/manifests/kube-apiserver.yaml` | Punto de entrada: autentica, valida y guarda cada cambio | `kubectl get --raw '/readyz?verbose'` |
| kube-scheduler | `cp` | Pod estático | `/etc/kubernetes/manifests/kube-scheduler.yaml` | Elige el nodo de cada pod nuevo | `kubectl -n kube-system get pod kube-scheduler-cp` |
| kube-controller-manager | `cp` | Pod estático | `/etc/kubernetes/manifests/kube-controller-manager.yaml` | Corre los controladores: réplicas, estado de los nodos, rangos de pods por nodo | `kubectl -n kube-system get pod kube-controller-manager-cp` |
| kubelet | `cp` y `worker1` | Servicio de systemd | `/usr/lib/systemd/system/kubelet.service` y `/var/lib/kubelet/config.yaml` | Arranca y vigila los pods de su nodo y reporta su estado | `systemctl status kubelet` |
| containerd | `cp` y `worker1` | Servicio de systemd | `/etc/containerd/config.toml` | Descarga imágenes y ejecuta los contenedores que pide el kubelet | `systemctl status containerd` y `sudo crictl ps` |
| Cilium (agente) | `cp` y `worker1` | DaemonSet `cilium` | Chart de Cilium 1.20.5 | Da IP a los pods y conecta los de un nodo con los del otro | `kubectl -n kube-system get daemonset cilium` y `cilium status` |
| CoreDNS | Cualquiera, 2 réplicas | Deployment `coredns` en `kube-system` | Lo instala `kubeadm init` | Resuelve los nombres de los Services | `kubectl -n kube-system get deployment coredns` |

Los anteriores son los que pide el enunciado. En este clúster también corren:

| Componente | Nodo | Forma en que corre | Para qué sirve | Verificación |
|---|---|---|---|---|
| kube-proxy | `cp` y `worker1` | DaemonSet `kube-proxy` | Traduce la IP de un Service y el NodePort a la IP de un pod | `kubectl -n kube-system get daemonset kube-proxy` |
| Operador de Cilium | Uno de los dos | Deployment `cilium-operator`, 1 réplica | Tareas de Cilium que se hacen una vez por clúster | `kubectl -n kube-system get deployment cilium-operator` |

## Quién mantiene a quién

```mermaid
flowchart TB
  systemd["systemd"] --> kubelet["kubelet"]
  systemd --> containerd["containerd"]
  kubelet -- "lee /etc/kubernetes/manifests" --> estaticos["Pods estáticos: etcd, apiserver, scheduler, controller-manager"]
  kubelet -- "pide contenedores por CRI" --> containerd
  estaticos -- "API" --> objetos["DaemonSets y Deployments: Cilium, kube-proxy, CoreDNS"]
  objetos -- "pods asignados a este nodo" --> kubelet
```

Este orden explica cómo arranca el clúster después de un reinicio: systemd levanta containerd y el kubelet, el
kubelet levanta los pods estáticos sin necesitar el API, y con el API arriba vuelve todo lo demás.

## Cómo distinguir cada forma

**Pod estático.** Lo crea el kubelet a partir de un archivo. El objeto que muestra `kubectl` es solo una copia para
consultar (*mirror pod*): borrarla con `kubectl delete pod` no detiene el contenedor. Se reconoce por tres señales:

- el nombre termina en el del nodo (`etcd-cp`);
- el dueño es el nodo, no un ReplicaSet;
- la anotación `kubernetes.io/config.source` vale `file`.

```bash
kubectl -n kube-system get pods -l tier=control-plane \
  -o custom-columns='POD:.metadata.name,DUEÑO:.metadata.ownerReferences[0].kind,ORIGEN:.metadata.annotations.kubernetes\.io/config\.source'
```

**Servicio de systemd.** No es un pod y `kubectl` no lo ve. El kubelet no puede ser un pod, porque es quien los
arranca.

```bash
systemctl is-active kubelet containerd
systemctl is-enabled kubelet containerd     # enabled: vuelve solo después de reiniciar la máquina
sudo journalctl -u kubelet -n 50 --no-pager
```

**DaemonSet.** Un pod por nodo, sin número de réplicas. La columna `DESIRED` es igual a la cantidad de nodos.

**Deployment.** Un número de réplicas que el scheduler reparte donde quepan. Las dos de CoreDNS prefieren nodos
distintos, pero no es obligatorio: pueden quedar en el mismo.

## containerd: el archivo y el proceso

Cambiar `/etc/containerd/config.toml` no tiene efecto hasta reiniciar containerd, así que el archivo y el proceso
pueden decir cosas distintas. Se comparan con:

```bash
sudo grep SystemdCgroup /etc/containerd/config.toml     # lo que dice el archivo
sudo crictl info | grep SystemdCgroup                   # lo que usa el proceso en marcha
```

## Comprobación completa

```bash
scripts/mapa-componentes.sh                                       # en cp y en worker1
scripts/mapa-componentes.sh docs/evidencias/bootstrap/mapa-cp.md  # además guarda la salida en Markdown
```

El script solo lee. Termina con `RESULTADO: PASA`, o con `RESULTADO: FALLA` y código de salida 1; cada línea que
empieza con `FALLA` dice qué encontró y qué esperaba. Si el kubelet acaba de arrancar, hay que esperar cerca de un
minuto: al principio los pods de ese nodo aparecen como no listos.

## Evidencia

| Evidencia | Estado |
|---|---|
| Salida del script en `cp` y `worker1` | Pendiente: se toma en el clúster del grupo |
| Salida después de reiniciar las dos máquinas | Pendiente: se toma en el clúster del grupo |

El script y los comandos de esta página se probaron el 16/12 en un ensayo con dos máquinas virtuales desechables y
las mismas versiones. El 18/12 se repitieron con todo el repositorio integrado; la salida en los dos nodos está en
[evidencias/ensayo-local-20261218/bootstrap/](evidencias/ensayo-local-20261218/bootstrap/). Esas pruebas no
reemplazan la evidencia del clúster del grupo.
