# Fallas provocadas en el clúster de ensayo

Ensayo local del 18/12/2026, entre las 20:01 y las 20:09 (hora de Guatemala; dentro de las salidas, 02:01 a
02:09 UTC del 19/12). Se provocó una falla a la vez, siempre con la aplicación `ticketera-demo` desplegada
(3 réplicas, NodePort 30080), y antes de pasar a la siguiente se corrigió y se comprobó que todo volvía a estar
sano. Las fallas 1 a 5 siguen [runbook-operacion.md](../../runbook-operacion.md) y
[runbook-runtime.md](../../runbook-runtime.md); la 6 sigue [runbook-control-plane.md](../../runbook-control-plane.md#4-kubelet-de-cp-detenido).

| # | Falla | Qué se vio | Corrección |
|---|---|---|---|
| 1 | kubelet de `worker1` detenido | `NotReady` a los 47 s; la aplicación siguió respondiendo 6/6 por las dos IPs | `systemctl start kubelet`: `Ready` de inmediato |
| 2 | Manifiesto del scheduler movido a `/tmp` | Una réplica nueva queda `Pending` sin eventos | Devolver el manifiesto: scheduler listo en 12 s |
| 3 | `SystemdCgroup = false` en `worker1` | Nada se rompe hasta reiniciar el kubelet; entonces pasa a `cgroupfs` y todos los pods del nodo se reinician | Volver a `true` y reiniciar containerd y kubelet |
| 4 | CoreDNS en 0 réplicas | `nslookup` falla al instante con `Connection refused`; el NodePort sigue en 200 | Volver a 2 réplicas: listo en 6 s |
| 5 | `kubectl drain worker1` | Drain en 6 s; las réplicas pasan a `cp` | `uncordon` y `rollout restart`: todo OK |
| 6 | kubelet de `cp` detenido | La API sigue respondiendo; `NotReady` a los 45 s; nadie recrea un contenedor del control plane si se detiene | `systemctl enable --now kubelet`: `Ready` en 1 s y el scheduler recreado |

## 1. kubelet de worker1 detenido

```bash
sudo systemctl stop kubelet        # en worker1
# en cp: esperar a que deje de estar Ready, ver taints, EndpointSlices y pods; NodePort por las dos IPs
sudo systemctl start kubelet       # corrección, en worker1
```

```text
== F1 kubelet de worker1 detenido
02:01:27
worker1 deja de estar Ready a los 47 s
NAME      STATUS     ROLES           AGE     VERSION
cp        Ready      control-plane   6m30s   v1.34.13
worker1   NotReady   <none>          4m39s   v1.34.13
node.kubernetes.io/unreachable:NoExecute
node.cilium.io/agent-not-ready:NoSchedule
node.kubernetes.io/unreachable:NoSchedule
NAME                   ADDRESSTYPE   PORTS   ENDPOINTS                                AGE
ticketera-demo-9dhdw   IPv4          80      192.168.1.73,192.168.1.1,192.168.0.114   3m46s
ticketera-demo-6c77cdf66d-42cl4 1/1 Running 3m46s
ticketera-demo-6c77cdf66d-lsllg 1/1 Running 3m46s
ticketera-demo-6c77cdf66d-svk9f 1/1 Running 3m46s
contenedores aún corriendo en worker1: 4
NodePort 10.23.0.10: 6/6
NodePort 10.23.0.11: 6/6
-- corrección
worker1 Ready de nuevo a los 0 s
taints: [{"effect":"NoExecute","key":"node.kubernetes.io/unreachable","timeAdded":"2026-12-19T02:02:14Z"},{"effect":"NoSchedule","key":"node.cilium.io/agent-not-ready"}]
ticketera-demo-9dhdw   IPv4   80    192.168.1.73,192.168.1.1,192.168.0.114   3m47s
```

- Los contenedores de `worker1` siguen corriendo sin kubelet, por eso el NodePort responde 6/6 por las dos IPs.
- 8 s después de `NotReady`, el EndpointSlice todavía lista los pods de `worker1`.
- Justo al volver a `Ready` los taints siguen puestos; el controlador de nodos los quita poco después. A las
  21:37 `worker1` no tenía ningún taint.

## 2. Scheduler fuera de /etc/kubernetes/manifests

```bash
sudo mv /etc/kubernetes/manifests/kube-scheduler.yaml /tmp/kube-scheduler.yaml   # en cp
kubectl -n ticketera scale deploy ticketera-demo --replicas=4                     # la réplica 4 necesita al scheduler
sudo find / -xdev -name 'kube-scheduler*.yaml'                                   # buscarlo, como dice el runbook
sudo mv /tmp/kube-scheduler.yaml /etc/kubernetes/manifests/kube-scheduler.yaml   # corrección
kubectl -n ticketera scale deploy ticketera-demo --replicas=3
```

```text
== F2 scheduler movido 02:03:05
contenedor del scheduler detenido a los 1 s
No resources found in kube-system namespace.
deployment.apps/ticketera-demo scaled
ticketera-demo-6c77cdf66d-42cl4 1/1 Running 4m47s
ticketera-demo-6c77cdf66d-lsllg 1/1 Running 4m47s
ticketera-demo-6c77cdf66d-svk9f 1/1 Running 4m47s
ticketera-demo-6c77cdf66d-zm69k 0/1 Pending <none>
pendiente: pod/ticketera-demo-6c77cdf66d-zm69k
No resources found in ticketera namespace.
(eventos del pod pendiente: arriba)
-- búsqueda y corrección según el runbook
/tmp/kube-scheduler.yaml
scheduler 1/1 a los 12 s
ticketera-demo-6c77cdf66d-42cl4 1/1 Running 5m
ticketera-demo-6c77cdf66d-lsllg 1/1 Running 5m
ticketera-demo-6c77cdf66d-svk9f 1/1 Running 5m
ticketera-demo-6c77cdf66d-zm69k 1/1 Running cp
deployment.apps/ticketera-demo scaled
deployment "ticketera-demo" successfully rolled out
No resources found
```

- Al sacar el manifiesto, el kubelet detiene el contenedor en 1 s y el pod espejo desaparece de `kube-system`.
- La réplica nueva queda `Pending` y no tiene eventos: sin scheduler nadie escribe `FailedScheduling`.

## 3. cgroups de containerd alterados (worker1)

Se cambió `SystemdCgroup = true` por `false` en `/etc/containerd/config.toml` y se miró en tres pasos, creando un
pod nuevo en `worker1` en cada uno:

```bash
sudo cp -p /etc/containerd/config.toml /etc/containerd/config.toml.bueno
sudo sed -i "s/SystemdCgroup = true/SystemdCgroup = false/" /etc/containerd/config.toml   # paso A
sudo systemctl restart containerd                                                       # paso B
sudo systemctl restart kubelet                                                          # paso C
# corrección
sudo sed -i "s/SystemdCgroup = false/SystemdCgroup = true/" /etc/containerd/config.toml
sudo systemctl restart containerd && sudo systemctl restart kubelet
```

```text
== F3 cgroups 02:03:51
-- paso A: archivo cambiado, nada reiniciado
archivo: SystemdCgroup = false | proceso: "SystemdCgroup": true | kubelet cgroupDriver: CgroupDriver":"systemd"
worker1   Ready   <none>   6m9s   v1.34.13
pod nuevo: cg-a 1/1 Running 0
 Normal Pulled pod/cg-a Container image "busybox:1.37" already present on machine
 Normal Created pod/cg-a Created container: cg-a
 Normal Started pod/cg-a Started container cg-a
-- paso B: solo containerd reiniciado
archivo: SystemdCgroup = false | proceso: "SystemdCgroup": false | kubelet cgroupDriver: CgroupDriver":"systemd"
worker1   Ready   <none>   6m40s   v1.34.13
pod nuevo: cg-b 1/1 Running 0
 Normal Pulled pod/cg-b Container image "busybox:1.37" already present on machine
 Normal Created pod/cg-b Created container: cg-b
 Normal Started pod/cg-b Started container cg-b
-- paso C: containerd y kubelet reiniciados
archivo: SystemdCgroup = false | proceso: "SystemdCgroup": false | kubelet cgroupDriver: CgroupDriver":"cgroupfs"
worker1   Ready   <none>   7m27s   v1.34.13
pod nuevo: cg-c 1/1 Running 0
 Normal Pulled pod/cg-c Container image "busybox:1.37" already present on machine
 Normal Created pod/cg-c Created container: cg-c
 Normal Started pod/cg-c Started container cg-c
Dec 19 02:04:50 worker1 kubelet[3040]: I1219 02:04:50.628653    3040 server.go:781] "--cgroups-per-qos enabled, but --cgroup-root was not specified.  Defaulting to /"
Dec 19 02:04:50 worker1 kubelet[3040]: I1219 02:04:50.628989    3040 container_manager_linux.go:270] "Container manager verified user specified cgroup-root exists" cgroupRoot=[]
Dec 19 02:04:50 worker1 kubelet[3040]: I1219 02:04:50.629068    3040 container_manager_linux.go:275] "Creating Container Manager object based on Node Config" nodeConfig={"NodeName":"worker1","RuntimeCgroupsName":"","SystemCgroupsName":"","KubeletCgroupsName":"
Dec 19 02:04:51 worker1 kubelet[3040]: I1219 02:04:51.674589    3040 reconciler_common.go:251] "operationExecutor.VerifyControllerAttachedVolume started for volume \"cilium-cgroup\" (UniqueName: \"kubernetes.io/host-path/8e35c15f-b567-4f73-92a0-f925fddbc4ac-ci
-- estado de los pods de worker1 tras el paso C
default cg-a 0/1 Error 0
default cg-b 0/1 Error 0
default cg-c 1/1 Running 0
kube-system cilium-xjv88 1/1 Running 2
kube-system kube-proxy-rgqlk 1/1 Running 2
ticketera ticketera-demo-6c77cdf66d-42cl4 1/1 Running 2
ticketera ticketera-demo-6c77cdf66d-lsllg 1/1 Running 2
cgroups de pods: systemd=2 cgroupfs=80
-- corrección (runbook-runtime: sed + restart containerd + restart kubelet)
igual a la copia buena
proceso: "SystemdCgroup": true | kubelet: CgroupDriver":"systemd"
pod "cg-c" deleted from default namespace
cp        Ready   control-plane   10m     v1.34.13
worker1   Ready   <none>          8m40s   v1.34.13
kube-system cilium-xjv88 1/1 Running 3
kube-system kube-proxy-rgqlk 1/1 Running 3
ticketera ticketera-demo-6c77cdf66d-42cl4 1/1 Running 3
ticketera ticketera-demo-6c77cdf66d-lsllg 1/1 Running 3
```

- **Paso A:** cambiar el archivo no hace nada mientras nadie reinicie containerd.
- **Paso B:** containerd ya usa `false` y el kubelet sigue con `systemd`. En los 25 s observados, el pod nuevo
  arrancó sin eventos `FailedCreatePodSandBox`.
- **Paso C:** al reiniciar el kubelet, toma `cgroupfs` de containerd. El nodo sigue `Ready`, pero todos sus pods se
  reinician (el contador pasa a 2), los pods `cg-a` y `cg-b` (con `restartPolicy: Never`) quedan en `Error`, y
  los cgroups de los pods pasan de `kubepods.slice` a `/sys/fs/cgroup/kubepods/`.
- La corrección deja el archivo igual a la copia buena y vuelve a `systemd`; los pods se reinician una vez más.

## 4. CoreDNS en cero réplicas

```bash
kubectl -n kube-system scale deployment coredns --replicas=0
kubectl exec prueba -- nslookup -timeout=3 kubernetes.default.svc.cluster.local
kubectl -n kube-system scale deployment coredns --replicas=2   # corrección
```

```text
== F4 CoreDNS en cero 02:06:42
réplicas originales: 2
deployment.apps/coredns scaled
coredns   0/0   0     0     10m
kube-dns-b26sd   IPv4   <unset>   <unset>   10m
6s    Normal   ScalingReplicaSet   deployment/coredns   Scaled down replica set coredns-66bc5c9577 from 2 to 0
-- DNS desde un pod:
nslookup: write to '10.96.0.10': Connection refused
command terminated with exit code 1
(rc=0, 0 s)
-- tráfico por IP y NodePort (no usan DNS):
10.23.0.10:30080 -> 200
10.23.0.11:30080 -> 200
-- corrección
deployment.apps/coredns scaled
Waiting for deployment "coredns" rollout to finish: 0 of 2 updated replicas are available...
Waiting for deployment "coredns" rollout to finish: 1 of 2 updated replicas are available...
deployment "coredns" successfully rolled out
listo en 6 s
kube-dns-b26sd   IPv4   9153,53,53   192.168.0.207,192.168.1.182   10m
Name:	kubernetes.default.svc.cluster.local
Address: 10.96.0.1

pod "prueba" deleted from default namespace
```

- El EndpointSlice de `kube-dns` queda sin direcciones (`<unset>`).
- `nslookup` falla al instante: `Connection refused` y código de salida 1. El `(rc=0, 0 s)` de la salida es el
  código de `tail`, que estaba al final de la tubería, no el de `nslookup`.
- El tráfico que no usa nombres sigue funcionando: NodePort 200 por las dos IPs.

## 5. Drain de worker1

```bash
kubectl drain worker1 --ignore-daemonsets
./scripts/verificar.sh drain
kubectl uncordon worker1                                      # corrección
kubectl -n ticketera rollout restart deploy/ticketera-demo
./scripts/verificar.sh post-drain
```

```text
== F5 drain 02:07:07
pod/ticketera-demo-6c77cdf66d-42cl4 evicted
pod/ticketera-demo-6c77cdf66d-lsllg evicted
pod/coredns-66bc5c9577-qppwg evicted
node/worker1 drained
drain en 6 s
cp        Ready                      control-plane   11m     v1.34.13
worker1   Ready,SchedulingDisabled   <none>          9m29s   v1.34.13
ticketera-demo-6c77cdf66d-l46k9 0/1 Running cp
ticketera-demo-6c77cdf66d-mckmt 0/1 Running cp
ticketera-demo-6c77cdf66d-svk9f 1/1 Running 8m36s
- **FALLA** nodos: 2 en total, 1 sin Ready (ver 01-nodos.txt)
- **FALLA** Deployment ticketera-demo: 1/3 réplicas listas (ver 03-despliegue.txt)
- **FALLA** pods en menos de 2 nodos: cp=3 
- **OK** NodePort 10.23.0.10:30080: 6/6 respuestas (ver 07-http.txt)
- **OK** NodePort 10.23.0.11:30080: 6/6 respuestas (ver 07-http.txt)
- Resultado: 3 comprobación(es) con FALLA
-- corrección
node/worker1 uncordoned
deployment.apps/ticketera-demo restarted
deployment "ticketera-demo" successfully rolled out
- **OK** 2 nodos, todos Ready
- **OK** Deployment ticketera-demo: 3/3 réplicas listas
- **OK** pods repartidos en 2 nodos: cp=1 worker1=2 
- **OK** NodePort 10.23.0.10:30080: 6/6 respuestas (ver 07-http.txt)
- **OK** NodePort 10.23.0.11:30080: 6/6 respuestas (ver 07-http.txt)
- Resultado: todas las comprobaciones OK
```

- Las réplicas pasan a `cp`; en ese momento dos todavía están arrancando (`0/1`).
- `verificar.sh drain` marca 3 FALLA. Las de réplicas y reparto son el estado esperado justo después del drain.
  La de "1 sin Ready" es un falso positivo: cuenta `Ready,SchedulingDisabled` como si no estuviera `Ready`.
- Después de `uncordon` y `rollout restart`, `verificar.sh post-drain` da todo OK, con réplicas en los dos nodos.

## 6. kubelet de cp detenido

```bash
sudo systemctl stop kubelet                       # en cp
kubectl get --raw /readyz                         # la API sigue respondiendo
sudo crictl stop <id del contenedor del scheduler>   # ¿alguien lo recrea sin kubelet?
sudo systemctl enable --now kubelet               # corrección
```

```text
== T12 kubelet de cp detenido 02:07:45
pods estáticos en containerd: 4 de 4
ok <- API
cp deja de estar Ready a los 45 s
cp        NotReady   control-plane   12m   v1.34.13
worker1   Ready      <none>          10m   v1.34.13
etcd-cp 1/1 Running
kube-apiserver-cp 1/1 Running
kube-controller-manager-cp 1/1 Running
kube-scheduler-cp 1/1 Running
contenedores aún corriendo: 10
-- ¿el kubelet recrea algo? borro el contenedor del scheduler
scheduler corriendo: 0
10.23.0.10:30080 -> 200
10.23.0.11:30080 -> 200
-- corrección
cp Ready a los 1 s
scheduler recreado por el kubelet: 1
etcd-cp 1/1 Running 1
kube-apiserver-cp 1/1 Running 1
kube-controller-manager-cp 1/1 Running 1
kube-scheduler-cp 0/1 Running 3
taints: 
```

- Los 4 contenedores del control plane siguen corriendo en containerd y `/readyz` responde `ok`.
- `kubectl` todavía muestra los pods del control plane `1/1`: es el último estado que informó el kubelet.
- Sin kubelet, el contenedor del scheduler detenido no vuelve. La aplicación sigue respondiendo por NodePort.
- Al encender el kubelet, `cp` vuelve a `Ready` en 1 s y el kubelet recrea el scheduler. En ese instante está
  `0/1` mientras arranca; a las 21:35 estaba `1/1` (ver [bootstrap/pods.md](bootstrap/pods.md)).
