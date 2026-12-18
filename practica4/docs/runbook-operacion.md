# Runbook de operación — Práctica 4

Cómo reconocer y corregir los cinco fallos del troubleshooting en vivo. Los comandos con `sudo` se ejecutan
en el nodo indicado; los de `kubectl`, en cp con el usuario sin privilegios. Este documento resume los
cinco casos; el detalle está en [runbook-runtime.md](runbook-runtime.md) (kubelet y containerd, integrante 1) y
[runbook-control-plane.md](runbook-control-plane.md) (scheduler, CoreDNS y kubelet de cp, integrante 2).

> Estado: procedimiento preparado sin clúster. Cada sección debe ensayarse en las VM antes de la calificación
> y marcarse como ensayada con la fecha y lo observado.

## 1. kubelet del worker detenido

- **Qué pasa:** el kubelet deja de renovar el Lease del nodo. Pasado el `node-monitor-grace-period`, worker1
  queda `NotReady` (condiciones `Unknown`, "Kubelet stopped posting node status") y recibe el taint
  `node.kubernetes.io/unreachable:NoExecute`. Sus pods se marcan no listos y salen de los endpoints del Service.
  Los contenedores siguen corriendo en containerd, porque nadie los detiene. A los 300 s (toleración por defecto)
  los pods se desalojan y el Deployment los recrea en cp.
- **Diagnóstico:** `kubectl get nodes`, `kubectl describe node worker1` (Conditions y Taints);
  en worker1, `systemctl status kubelet` y `journalctl -u kubelet --since "10 min ago"`.
- **Corrección:** en worker1, `sudo systemctl start kubelet`, y `sudo systemctl enable kubelet` si además
  lo deshabilitaron. Verifica con `kubectl get nodes -w`.

## 2. Manifiesto del scheduler fuera de /etc/kubernetes/manifests

- **Qué pasa:** el kubelet de cp vigila `staticPodPath` (`/etc/kubernetes/manifests`). Al desaparecer el
  archivo, detiene el pod estático `kube-scheduler-cp`. Los pods que ya corren siguen igual, pero los pods nuevos
  quedan `Pending` sin nodo asignado y sin eventos `FailedScheduling`, porque no hay scheduler que los evalúe.
- **Diagnóstico:** `kubectl -n kube-system get pods -l component=kube-scheduler`, `ls /etc/kubernetes/manifests`,
  `sudo crictl ps --name kube-scheduler`. Para provocar el síntoma:
  `kubectl -n ticketera scale deploy ticketera-demo --replicas=4` → el pod nuevo queda `Pending`.
- **Corrección:** `sudo mv <ruta>/kube-scheduler.yaml /etc/kubernetes/manifests/`. El kubelet lo levanta en
  segundos. No dejes copias de respaldo dentro de esa carpeta, porque el kubelet intentaría ejecutarlas también.
  Vuelve a `--replicas=3`.

## 3. cgroups de containerd alterados (`SystemdCgroup = false`)

- **Qué pasa:** kubeadm configura el kubelet con `cgroupDriver: systemd`. Si containerd pasa a cgroupfs y se
  reinicia, los dos dejan de coincidir: fallan sandboxes y contenedores nuevos, y los pods del sistema reinician
  o quedan en `CrashLoopBackOff`. El cambio no surte efecto hasta reiniciar containerd, porque lee la
  configuración al arrancar.
- **Diagnóstico:** `grep -n SystemdCgroup /etc/containerd/config.toml`, configuración efectiva con
  `sudo containerd config dump | grep -i systemdcgroup`, `grep cgroupDriver /var/lib/kubelet/config.yaml`,
  `journalctl -u containerd -u kubelet --since "10 min ago" | grep -i cgroup`.
- **Corrección:** volver a `SystemdCgroup = true`, `sudo systemctl restart containerd` y
  `sudo systemctl restart kubelet`. Verifica con `kubectl get nodes` y `kubectl -n kube-system get pods`.

## 4. CoreDNS escalado a cero

- **Qué pasa:** no quedan endpoints para el Service `kube-dns`, así que falla la resolución de nombres dentro
  de los pods (`<servicio>.<namespace>.svc`). El tráfico por IP y el NodePort desde fuera siguen funcionando,
  porque no usan DNS. Por eso `curl <IP-nodo>:30080` sigue respondiendo: no es la prueba correcta para este fallo.
- **Diagnóstico:** `kubectl -n kube-system get deploy coredns` (0/0),
  `kubectl -n kube-system get endpointslices -l kubernetes.io/service-name=kube-dns`, y una prueba de DNS:
  `kubectl run dnstest --rm -it --restart=Never --image=busybox:1.36 -- nslookup kubernetes.default`.
- **Corrección:** `kubectl -n kube-system scale deploy coredns --replicas=2` (las 2 réplicas que deja kubeadm)
  y repetir la prueba de DNS.

## 5. Nodo vaciado con `kubectl drain`

- **Qué pasa:** drain acordona el nodo (`SchedulingDisabled`, taint `node.kubernetes.io/unschedulable`) y desaloja
  sus pods. No desaloja los DaemonSets (agente de Cilium), que exigen `--ignore-daemonsets`, ni los pods estáticos.
  El Deployment recrea las réplicas en el otro nodo: `ticketera-demo` usa `nodeTaintsPolicy: Honor`, así que el
  nodo acordonado no cuenta para el reparto y las 3 réplicas caben en el nodo restante. Si cp aún tuviera su
  taint y se vaciara worker1, las réplicas quedarían `Pending`.
- **Diagnóstico:** `kubectl get nodes` (`SchedulingDisabled`), `kubectl -n ticketera get pods -o wide`,
  `./scripts/verificar.sh drain` (la comprobación de reparto saldrá en FALLA mientras dure el drain; es lo esperado).
- **Corrección:** `kubectl uncordon <nodo>`. Los pods no se rebalancean solos: para repartirlos de nuevo,
  `kubectl -n ticketera rollout restart deploy/ticketera-demo` y luego `./scripts/verificar.sh post-drain`.
  No uses `--force` ni `--delete-emptydir-data` en nuestras pruebas.

## Preguntas de decisión (para todos)

- **¿Por qué el alias k8scp y no la IP de cp?** `controlPlaneEndpoint` queda grabado en los certificados del API
  server (SAN) y en los kubeconfig de admin, kubelet y nodos unidos. Con un alias, si cambia la IP o se agrega un
  balanceador con más control planes, basta con actualizar `/etc/hosts` o DNS, sin regenerar certificados ni volver
  a unir nodos. kubeadm solo permite sumar control planes si `controlPlaneEndpoint` se definió en el `init`.
- **¿Qué pasa con los pods del control plane si se detiene el kubelet de cp?** Son pods estáticos: los gestiona el
  kubelet desde `/etc/kubernetes/manifests`, no el API server. Al detenerlo, sus contenedores siguen corriendo en
  containerd y la API sigue respondiendo, pero nadie los reinicia si fallan y no se aplican cambios en los
  manifiestos. cp pasa a `NotReady`, el estado de sus pods espejo queda desactualizado, y los pods normales de cp
  se desalojan tras la toleración de 300 s; los pods espejo de los estáticos no.
