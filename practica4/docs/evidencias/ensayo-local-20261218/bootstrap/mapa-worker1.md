# Componentes de worker1 (scripts/mapa-componentes.sh)

```text
Componentes vistos desde worker1, 2026-12-19 03:36:00 UTC

== Servicios de systemd de este nodo
PASA  containerd activo: active
PASA  containerd arranca con la máquina: enabled
PASA  kubelet activo: active
PASA  kubelet arranca con la máquina: enabled
PASA  SystemdCgroup en el archivo de containerd: true
PASA  SystemdCgroup en el containerd en marcha: true
Manifiestos de pods estáticos en /etc/kubernetes/manifests:
PASA  crictl instalado (paquete cri-tools): si
Contenedores en containerd:
CONTAINER           IMAGE               CREATED             STATE               NAME                ATTEMPT             POD ID              POD                              NAMESPACE
9fef5d7a387b3       93f9c72967dbc       About an hour ago   Running             nginx               0                   d8a007df1cd8a       ticketera-demo-c98d964c4-5lc76   ticketera
042ca2e950a93       93f9c72967dbc       About an hour ago   Running             nginx               0                   5c110c8c1f50c       ticketera-demo-c98d964c4-tvdhx   ticketera
d394b30a6d1dc       33f1b95a921dd       About an hour ago   Running             cilium-agent        3                   df76620469db9       cilium-xjv88                     kube-system
d7cb398b98d57       85c0d6b2dfc41       2 hours ago         Running             kube-proxy          3                   914dafbc2f46d       kube-proxy-rgqlk                 kube-system

kubectl no está configurado en este nodo: la parte del clúster se revisa en cp

RESULTADO: PASA
```
