# Runbook del control plane y la red

Qué se ve, por qué pasa y cómo se corrige cada falla del control plane y del DNS. Los tiempos y las salidas son del
ensayo del 16/12, con dos máquinas virtuales desechables y las versiones de [acuerdos.md](acuerdos.md); pueden
variar en el clúster del grupo.

## Índice

1. [Diagnóstico rápido](#1-diagnóstico-rápido)
2. [Scheduler fuera de /etc/kubernetes/manifests](#2-scheduler-fuera-de-etckubernetesmanifests)
3. [CoreDNS en cero réplicas](#3-coredns-en-cero-réplicas)
4. [Kubelet de cp detenido](#4-kubelet-de-cp-detenido)
5. [kubectl no responde](#5-kubectl-no-responde)
6. [Cómo repetir los ensayos](#6-cómo-repetir-los-ensayos)

Los runbooks de las otras fallas son `runbook-runtime.md` (kubelet de `worker1` y cgroups de containerd) y
`runbook-operacion.md` (`kubectl drain`).

## 1. Diagnóstico rápido

En este orden. Cada paso descarta una capa.

```bash
kubectl get nodes                              # ¿responde el API? ¿los dos en Ready?
kubectl -n kube-system get pods -o wide        # ¿están los cuatro del control plane, Cilium, kube-proxy y CoreDNS?
kubectl -n kube-system get deployments         # ¿algún 0/0?
sudo ls /etc/kubernetes/manifests              # en cp: cuatro archivos .yaml
systemctl is-active kubelet containerd         # en cada nodo
```

| Lo que se ve | Falla | Sección |
|---|---|---|
| Pods nuevos en `Pending` **sin eventos**, nodos en `Ready` | No hay scheduler | [2](#2-scheduler-fuera-de-etckubernetesmanifests) |
| `coredns 0/0`; por nombre no conecta y por IP sí | CoreDNS en cero | [3](#3-coredns-en-cero-réplicas) |
| `cp` en `NotReady`, pero `kubectl` responde | Kubelet de `cp` detenido | [4](#4-kubelet-de-cp-detenido) |
| `worker1` en `NotReady` | Kubelet o containerd de `worker1` | `runbook-runtime.md` |
| Nodo en `Ready,SchedulingDisabled` | `cordon` o `drain` | `runbook-operacion.md` |
| `kubectl` no conecta | API server, etcd o el alias `k8scp` | [5](#5-kubectl-no-responde) |

`scripts/mapa-componentes.sh` hace todas estas comprobaciones de una vez.

## 2. Scheduler fuera de /etc/kubernetes/manifests

**Qué pasa.** El kubelet vigila esa carpeta. Al desaparecer `kube-scheduler.yaml`, detiene el contenedor y borra su
copia del API. En el ensayo tardó 2 segundos.

**Síntomas**

- El pod `kube-scheduler-cp` ya no existe. No está en error: no aparece.
- Los nodos siguen en `Ready` y los pods que ya corrían siguen atendiendo.
- Todo pod nuevo queda en `Pending`, con `Node: <none>` y `Events: <none>`.

La falta de eventos es la pista. Cuando un pod no cabe por recursos o por un taint, el scheduler deja un evento
`FailedScheduling` que lo explica. Si no hay ningún evento, nadie intentó ubicarlo.

**Confirmar**

```bash
kubectl -n kube-system get pods -l component=kube-scheduler     # No resources found
sudo crictl ps --name kube-scheduler                            # vacío
sudo ls /etc/kubernetes/manifests                               # faltará kube-scheduler.yaml
```

**Corregir**

```bash
sudo find / -xdev -name 'kube-scheduler*.yaml' 2>/dev/null      # a dónde lo movieron
sudo mv <ruta encontrada> /etc/kubernetes/manifests/kube-scheduler.yaml
```

No hace falta `kubectl apply` ni reiniciar el kubelet. Si el archivo se perdió, kubeadm lo vuelve a generar:

```bash
sudo kubeadm init phase control-plane scheduler --config kubeadm/kubeadm-config.yaml
```

**Comprobar**

```bash
kubectl -n kube-system get pods -l component=kube-scheduler     # 1/1 Running
kubectl get pods -A --field-selector=status.phase=Pending       # vacío
```

En el ensayo el scheduler quedó en `1/1` a los 21 segundos, y el pod pendiente se ubicó solo.

## 3. CoreDNS en cero réplicas

**Qué pasa.** El Service `kube-dns` (`10.96.0.10`) sigue existiendo, pero sin pods detrás. Los pods no pueden
resolver nombres, ni internos ni externos. La red funciona.

**Síntomas**

- `kubectl -n kube-system get deployment coredns` muestra `0/0`. No hay pods en error, por eso es fácil pasarlo por
  alto.
- Desde un pod, `wget http://<servicio>` responde `bad address`, y `nslookup` termina en
  `write to '10.96.0.10': Connection refused` (a veces antes aparece `connection timed out; no servers could be
  reached`). Falla al instante: el Service no tiene a quién mandar la consulta.
- Con la IP del Service sí responde, y el NodePort también: ninguno de los dos usa DNS.

**Confirmar**

```bash
kubectl -n kube-system get deployment coredns
kubectl -n kube-system get endpointslices -l k8s-app=kube-dns   # ENDPOINTS <unset>
kubectl -n kube-system get events --field-selector involvedObject.name=coredns   # Scaled down ... to 0
```

**Corregir**

```bash
kubectl -n kube-system scale deployment coredns --replicas=2
kubectl -n kube-system rollout status deployment coredns
```

Dos es el valor que instala kubeadm.

**Comprobar**

```bash
kubectl run prueba --image=busybox:1.37 --restart=Never --command -- sleep 600
kubectl wait pod/prueba --for=condition=Ready --timeout=90s
kubectl exec prueba -- nslookup kubernetes.default.svc.cluster.local
kubectl delete pod prueba --now
```

En el ensayo el DNS volvió en 2 segundos.

Si CoreDNS tiene réplicas pero están en `Pending`, el problema es otro: falta la red de pods (Cilium) o no hay
scheduler.

## 4. Kubelet de cp detenido

La explicación está en [decisiones.md](decisiones.md#qué-pasa-con-los-pods-del-control-plane-si-se-detiene-el-kubelet-del-cp).

**Síntomas**

- `kubectl` responde con normalidad y los contenedores del control plane siguen en `sudo crictl ps`.
- Antes de un minuto, `cp` pasa a `NotReady` con el mensaje `Kubelet stopped posting node status`.
- Los pods de aplicaciones que corrían en `cp` dejan de recibir tráfico de los Services.

**Confirmar y corregir**, en `cp`:

```bash
systemctl status kubelet --no-pager
sudo journalctl -u kubelet -n 30 --no-pager      # si se detuvo por un error, la causa está aquí
sudo systemctl enable --now kubelet              # enable: que también arranque con la máquina
```

**Comprobar**

```bash
kubectl get nodes
kubectl -n kube-system get pods -l tier=control-plane
```

Mientras el kubelet está detenido no hay que confiar en el estado que muestra `kubectl` para los pods de ese nodo:
es el último que se reportó. Lo real se ve con `sudo crictl ps -a`.

## 5. kubectl no responde

```bash
getent hosts k8scp                               # ¿el alias apunta a cp?
curl -k https://k8scp:6443/livez                 # ok: el API está vivo y el problema es el kubeconfig
```

Si el API no responde, en `cp`:

```bash
systemctl is-active containerd kubelet
sudo ls /etc/kubernetes/manifests                # ¿están kube-apiserver.yaml y etcd.yaml?
sudo crictl ps -a --name 'kube-apiserver|etcd'
sudo crictl logs <id del contenedor>
```

Si no hay etcd, el API server tampoco funciona: se revisa primero etcd. Después de reiniciar `cp`, es normal que
`kubectl` no conecte durante el primer minuto, mientras arrancan los pods estáticos.

## 6. Cómo repetir los ensayos

Uno a la vez, avisando al grupo y con todo en `Ready` antes de empezar.

```bash
# Scheduler. La copia va fuera de la carpeta: el kubelet también lee lo que se guarde dentro con otro nombre
sudo mv /etc/kubernetes/manifests/kube-scheduler.yaml /root/
kubectl run prueba --image=nginx:1.29-alpine && kubectl describe pod prueba
sudo mv /root/kube-scheduler.yaml /etc/kubernetes/manifests/
kubectl delete pod prueba

# CoreDNS
kubectl -n kube-system scale deployment coredns --replicas=0
kubectl -n kube-system scale deployment coredns --replicas=2

# Kubelet de cp
sudo systemctl stop kubelet && sudo crictl ps && kubectl get nodes
sudo systemctl start kubelet
```

| Ensayo en el clúster del grupo | Estado |
|---|---|
| Scheduler movido | Pendiente |
| CoreDNS en cero | Pendiente |
| Kubelet de `cp` detenido | Pendiente |

Los tres se repitieron el 18/12 en el clúster de ensayo, ya con todo el repositorio integrado. Las salidas están
en [evidencias/ensayo-local-20261218/fallas.md](evidencias/ensayo-local-20261218/fallas.md); no reemplazan las del
clúster del grupo.
