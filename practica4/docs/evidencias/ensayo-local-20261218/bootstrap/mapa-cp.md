# Componentes de cp (scripts/mapa-componentes.sh)

Tomada en cp, 2026-12-19 03:35:56 UTC.

```text
Componentes vistos desde cp, 2026-12-19 03:35:56 UTC

== Servicios de systemd de este nodo
PASA  containerd activo: active
PASA  containerd arranca con la máquina: enabled
PASA  kubelet activo: active
PASA  kubelet arranca con la máquina: enabled
PASA  SystemdCgroup en el archivo de containerd: true
PASA  SystemdCgroup en el containerd en marcha: true
Manifiestos de pods estáticos en /etc/kubernetes/manifests:
  etcd.yaml
  kube-apiserver.yaml
  kube-controller-manager.yaml
  kube-scheduler.yaml
PASA  crictl instalado (paquete cri-tools): si
Contenedores en containerd:
CONTAINER           IMAGE               CREATED             STATE               NAME                      ATTEMPT             POD ID              POD                                NAMESPACE
d7349531e0841       9bae5d7718d4b       About an hour ago   Running             kube-scheduler            3                   79c36f0af7009       kube-scheduler-cp                  kube-system
4860f1c939f01       93f9c72967dbc       About an hour ago   Running             nginx                     0                   eb619991fe03d       ticketera-demo-c98d964c4-wch9x     ticketera
ca684cd44e62b       52546a367cc9e       About an hour ago   Running             coredns                   0                   1e72f4c619254       coredns-66bc5c9577-4rqsn           kube-system
2df29c363ad95       52546a367cc9e       About an hour ago   Running             coredns                   0                   8c67d1bac7ef6       coredns-66bc5c9577-w2n72           kube-system
893588b0c9707       33f1b95a921dd       2 hours ago         Running             cilium-agent              1                   87da48202743b       cilium-rbmsx                       kube-system
cb43858579d60       85c0d6b2dfc41       2 hours ago         Running             kube-proxy                1                   a07819845f765       kube-proxy-g26fc                   kube-system
9901a6d9d8e51       56a7372da2360       2 hours ago         Running             cilium-operator           1                   a942623e8756f       cilium-operator-5646c8f9fc-77rxw   kube-system
558cc9411a667       b7ec363721e4f       2 hours ago         Running             kube-apiserver            1                   a792ef77e85f8       kube-apiserver-cp                  kube-system
6a2c7e25258f4       87f5c4dfd934f       2 hours ago         Running             kube-controller-manager   1                   2eb2734136285       kube-controller-manager-cp         kube-system
34ca8a86045f6       a3e246e9556e9       2 hours ago         Running             etcd                      1                   38bdf4a9d2660       etcd-cp                            kube-system

== Nodos
NAME      STATUS   ROLES           AGE    VERSION    INTERNAL-IP   EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION      CONTAINER-RUNTIME
cp        Ready    control-plane   100m   v1.34.13   10.23.0.10    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
worker1   Ready    <none>          98m    v1.34.13   10.23.0.11    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
PASA  Nodos Ready: 2

== Control plane: pods estáticos (Node como dueño y origen file)
PASA  etcd: Node/file/true
PASA  kube-apiserver: Node/file/true
PASA  kube-controller-manager: Node/file/true
PASA  kube-scheduler: Node/file/true

== DaemonSets: un pod por nodo
PASA  cilium: 2
PASA  kube-proxy: 2

== Deployments de kube-system
PASA  coredns: 2 de 2
PASA  cilium-operator: 1 de 1

== Dónde corre cada pod
NAME                               READY   STATUS    RESTARTS      AGE    IP              NODE      NOMINATED NODE   READINESS GATES
cilium-operator-5646c8f9fc-77rxw   1/1     Running   1 (96m ago)   99m    10.23.0.10      cp        <none>           <none>
cilium-rbmsx                       1/1     Running   1 (96m ago)   99m    10.23.0.10      cp        <none>           <none>
cilium-xjv88                       1/1     Running   3 (90m ago)   98m    10.23.0.11      worker1   <none>           <none>
coredns-66bc5c9577-4rqsn           1/1     Running   0             88m    192.168.0.172   cp        <none>           <none>
coredns-66bc5c9577-w2n72           1/1     Running   0             89m    192.168.0.207   cp        <none>           <none>
etcd-cp                            1/1     Running   1 (96m ago)   100m   10.23.0.10      cp        <none>           <none>
kube-apiserver-cp                  1/1     Running   1 (96m ago)   100m   10.23.0.10      cp        <none>           <none>
kube-controller-manager-cp         1/1     Running   1 (96m ago)   100m   10.23.0.10      cp        <none>           <none>
kube-proxy-g26fc                   1/1     Running   1 (96m ago)   99m    10.23.0.10      cp        <none>           <none>
kube-proxy-rgqlk                   1/1     Running   3 (90m ago)   98m    10.23.0.11      worker1   <none>           <none>
kube-scheduler-cp                  1/1     Running   3 (87m ago)   92m    10.23.0.10      cp        <none>           <none>

RESULTADO: PASA
```
