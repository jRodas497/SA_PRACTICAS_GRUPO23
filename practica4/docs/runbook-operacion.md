# Runbook de operación — Práctica 4

Cómo reconocer y corregir los cinco fallos del troubleshooting en vivo. Los comandos con `sudo` se ejecutan
en el nodo indicado; los de `kubectl`, en cp con el usuario sin privilegios. Este documento resume los
cinco casos; el detalle está en [runbook-runtime.md](runbook-runtime.md) (kubelet y containerd, integrante 1) y
[runbook-control-plane.md](runbook-control-plane.md) (scheduler, CoreDNS y kubelet de cp, integrante 2).

> **Estado de los ensayos.** Los cinco fallos, más el kubelet de cp detenido, se provocaron y corrigieron uno a uno
> el 18/12/2026 en el ensayo local del integrante 2: mismo kubeadm, containerd, Cilium y aplicación, en la red
> `10.23.0.0/24` ([fallas.md](evidencias/ensayo-local-20261218/fallas.md)). El drain también se probó en el clúster
> del grupo ([drain-20261218-003855](evidencias/drain-20261218-003855/)). Cada sección cierra con lo observado.

## 1. kubelet del worker detenido

- **Qué pasa:** el kubelet deja de renovar el Lease del nodo. Pasado el `node-monitor-grace-period` (unos 50 s),
  worker1 queda `NotReady` (condiciones `Unknown`, "Kubelet stopped posting node status") y recibe los taints
  `node.kubernetes.io/unreachable` (`NoExecute` y `NoSchedule`). Los contenedores siguen corriendo en containerd,
  porque nadie los detiene, así que la aplicación sigue respondiendo. A los 300 s (toleración por defecto) los pods
  se desalojan y el Deployment los recrea en cp.
- **Diagnóstico:** `kubectl get nodes`, `kubectl describe node worker1` (Conditions y Taints);
  en worker1, `systemctl status kubelet` y `journalctl -u kubelet --since "10 min ago"`.
- **Corrección:** en worker1, `sudo systemctl start kubelet`, y `sudo systemctl enable kubelet` si además
  lo deshabilitaron. Verifica con `kubectl get nodes -w`.
- **Ensayado:** `NotReady` a los 47 s, con los dos taints `unreachable`. El NodePort siguió respondiendo 6/6 por las
  dos IPs y, 8 s después de `NotReady`, el EndpointSlice todavía listaba los pods de worker1. Con
  `systemctl start kubelet`, `Ready` de inmediato. No se esperó a los 300 s.

## 2. Manifiesto del scheduler fuera de /etc/kubernetes/manifests

- **Qué pasa:** el kubelet de cp vigila `staticPodPath` (`/etc/kubernetes/manifests`). Al desaparecer el
  archivo, detiene el pod estático `kube-scheduler-cp`. Los pods que ya corren siguen igual, pero los pods nuevos
  quedan `Pending` sin nodo asignado y sin eventos `FailedScheduling`, porque no hay scheduler que los evalúe.
- **Diagnóstico:** `kubectl -n kube-system get pods -l component=kube-scheduler`, `ls /etc/kubernetes/manifests`,
  `sudo crictl ps --name kube-scheduler`. Para provocar el síntoma:
  `kubectl -n ticketera scale deploy ticketera-demo --replicas=4` → el pod nuevo queda `Pending`.
  Para encontrar el manifiesto: `sudo find / -xdev -name 'kube-scheduler*.yaml'`.
- **Corrección:** `sudo mv <ruta>/kube-scheduler.yaml /etc/kubernetes/manifests/`. El kubelet lo levanta en
  segundos. No dejes copias de respaldo dentro de esa carpeta, porque el kubelet intentaría ejecutarlas también.
  Vuelve a `--replicas=3`.
- **Ensayado:** el kubelet detuvo el contenedor en 1 s y el pod espejo desapareció de `kube-system`. La cuarta
  réplica quedó `Pending` sin ningún evento. Al devolver el manifiesto, el scheduler estuvo `1/1` en 12 s y la
  réplica pendiente se programó.

## 3. cgroups de containerd alterados (`SystemdCgroup = false`)

- **Qué pasa:** en Kubernetes 1.34 el kubelet le pregunta a containerd qué driver de cgroups usar, y no se queda con
  el `cgroupDriver: systemd` de su propio archivo. Por eso el efecto depende de qué se reinicie:
  - **Solo se cambia el archivo:** no pasa nada, porque containerd lee la configuración al arrancar.
  - **Se reinicia containerd:** containerd pasa a `cgroupfs` y el kubelet sigue con `systemd` hasta su próximo
    arranque. En el ensayo no falló nada visible.
  - **Se reinicia también el kubelet:** el kubelet adopta `cgroupfs`. El nodo **sigue `Ready`**, pero todos sus pods
    se reinician (sube el contador `RESTARTS`) y los cgroups de los pods pasan de `kubepods.slice` a
    `/sys/fs/cgroup/kubepods/`. Puede parecer que todo funciona, pero ya no es la configuración pedida.
- **Diagnóstico:** como el nodo sigue `Ready`, hay que comparar el archivo con lo que usan los procesos:
  - archivo: `grep -n SystemdCgroup /etc/containerd/config.toml`, y combinado con lo importado:
    `sudo containerd config dump | grep -i systemdcgroup`;
  - containerd en marcha: `sudo crictl info | grep -i systemdcgroup`;
  - kubelet en marcha: `kubectl get --raw /api/v1/nodes/worker1/proxy/configz | grep -o '"cgroupDriver":"[a-z]*"'`;
  - pista en los pods: `kubectl get pods -A -o wide` (todos los del nodo con un reinicio reciente).
- **Corrección:** volver a `SystemdCgroup = true` (o restaurar la copia `config.toml.bueno`),
  `sudo systemctl restart containerd` y luego `sudo systemctl restart kubelet`. Los pods del nodo se reinician una
  vez más. Verifica con `sudo crictl info | grep -i systemdcgroup` (true) y `kubectl get pods -A -o wide`.
- **Ensayado** en worker1, en tres pasos y creando un pod nuevo en cada uno: con el archivo cambiado y con solo
  containerd reiniciado, el pod nuevo arrancó sin eventos `FailedCreatePodSandBox`. Al reiniciar el kubelet, este
  pasó a `cgroupfs`: Cilium, kube-proxy y las réplicas del nodo se reiniciaron, y los pods de prueba con
  `restartPolicy: Never` quedaron en `Error`. La corrección devolvió `systemd`.

## 4. CoreDNS escalado a cero

- **Qué pasa:** no quedan endpoints para el Service `kube-dns`, así que falla la resolución de nombres dentro
  de los pods (`<servicio>.<namespace>.svc`). El tráfico por IP y el NodePort desde fuera siguen funcionando,
  porque no usan DNS. Por eso `curl <IP-nodo>:30080` sigue respondiendo: no es la prueba correcta para este fallo.
- **Diagnóstico:** `kubectl -n kube-system get deploy coredns` (0/0),
  `kubectl -n kube-system get endpointslices -l kubernetes.io/service-name=kube-dns`, y una prueba de DNS:
  `kubectl run dnstest --rm -it --restart=Never --image=busybox:1.36 -- nslookup kubernetes.default`.
- **Corrección:** `kubectl -n kube-system scale deploy coredns --replicas=2` (las 2 réplicas que deja kubeadm)
  y repetir la prueba de DNS.
- **Ensayado:** el EndpointSlice de `kube-dns` quedó sin direcciones y `nslookup` falló al instante con
  `write to '10.96.0.10': Connection refused`. El NodePort siguió respondiendo 200 por las dos IPs. Con 2 réplicas,
  DNS listo en 6 s.

## 5. Nodo vaciado con `kubectl drain`

- **Qué pasa:** drain acordona el nodo (`SchedulingDisabled`, taint `node.kubernetes.io/unschedulable`) y desaloja
  sus pods. No desaloja los DaemonSets (Cilium y kube-proxy), que exigen `--ignore-daemonsets`, ni los pods
  estáticos. Sí desaloja CoreDNS si alguna réplica estaba en ese nodo. El Deployment recrea las réplicas en el otro
  nodo: `ticketera-demo` usa `nodeTaintsPolicy: Honor`, así que el nodo acordonado no cuenta para el reparto y las 3
  réplicas caben en el nodo restante. Si cp aún tuviera su taint y se vaciara worker1, las réplicas quedarían
  `Pending`.
- **Diagnóstico:** `kubectl get nodes` (`SchedulingDisabled`), `kubectl -n ticketera get pods -o wide`,
  `./scripts/verificar.sh drain`. Mientras dure el drain, ese script marca FALLA en el reparto, que es lo esperado,
  y también en nodos: cuenta `Ready,SchedulingDisabled` como si no fuera `Ready`, aunque el nodo está vivo.
- **Corrección:** `kubectl uncordon <nodo>`. Los pods no se rebalancean solos: para repartirlos de nuevo,
  `kubectl -n ticketera rollout restart deploy/ticketera-demo` y luego `./scripts/verificar.sh post-drain`.
  No uses `--force` ni `--delete-emptydir-data` en nuestras pruebas.
- **Ensayado en el clúster del grupo** ([drain-20261218-003855](evidencias/drain-20261218-003855/) y el análisis en
  [checklist-pruebas.md](checklist-pruebas.md#prueba-de-drain-lo-que-muestra-la-evidencia)): las 2 réplicas de
  worker1 pasaron a cp sin quedar `Pending`, el NodePort respondió todo el tiempo por las dos IPs y, tras `uncordon`
  y `rollout restart`, el reparto volvió a cp=1 y worker1=2. En el ensayo local, el drain tardó 6 s y también
  desalojó una réplica de CoreDNS.

## Preguntas de decisión (para todos)

- **¿Por qué el alias k8scp y no la IP de cp?** `controlPlaneEndpoint` queda grabado en los certificados del API
  server (SAN) y en los kubeconfig de admin, kubelet y nodos unidos. Con un alias, si cambia la IP o se agrega un
  balanceador con más control planes, basta con actualizar `/etc/hosts` o DNS, sin regenerar certificados ni volver
  a unir nodos. kubeadm solo permite sumar control planes si `controlPlaneEndpoint` se definió en el `init`.
- **¿Qué pasa con los pods del control plane si se detiene el kubelet de cp?** Son pods estáticos: los gestiona el
  kubelet desde `/etc/kubernetes/manifests`, no el API server. Al detenerlo, sus contenedores siguen corriendo en
  containerd y la API sigue respondiendo, pero nadie los reinicia si fallan y no se aplican cambios en los
  manifiestos. cp pasa a `NotReady`, el estado de sus pods espejo queda desactualizado, y los pods normales de cp
  se desalojan tras la toleración de 300 s; los pods espejo de los estáticos no. **Ensayado:** con el kubelet de cp
  detenido, `/readyz` respondió `ok`, cp pasó a `NotReady` a los 45 s y `kubectl` seguía mostrando los pods del
  control plane en `1/1`, que es el último estado informado. Al detener a mano el contenedor del scheduler, nadie
  lo recreó. Con `systemctl enable --now kubelet`, cp volvió a `Ready` en 1 s y el kubelet recreó el scheduler.
