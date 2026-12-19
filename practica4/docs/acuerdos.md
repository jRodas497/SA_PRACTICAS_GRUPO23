# Acuerdos de la práctica 4

Cada integrante completa su sección. Un valor acordado no se cambia sin avisar y actualizar este archivo en el
mismo Pull Request.

## 1. Máquinas virtuales y red (integrante 1)

Pendiente: equipo anfitrión, hipervisor, red virtual, IP de cada nodo, puerta de enlace y DNS.

El clúster pone estas condiciones a la red de las máquinas:

| Condición | Motivo |
|---|---|
| La red de las máquinas no puede estar dentro de `192.168.0.0/16` | Es el rango de los pods y lo fija el enunciado. La red `default` de libvirt (`192.168.122.0/24`) y la red solo-anfitrión de VirtualBox (`192.168.56.0/24`) caen dentro |
| Tampoco dentro de `10.96.0.0/12` (de `10.96.0.0` a `10.111.255.255`) | Es el rango de los Services |
| Red NAT propia, no un puente a la red de la casa | Las redes caseras suelen ser `192.168.0.0/24` o `192.168.1.0/24`, que coinciden con los rangos de pods de `cp` y `worker1` |
| DNS de los nodos fuera de `192.168.0.0/16` | Con `192.168.0.1` como DNS, los nodos buscarían el servidor dentro de la red de pods |

Propuesta: red NAT `10.23.0.0/24`, puerta de enlace y DNS en `10.23.0.1`, `cp` en `10.23.0.10` y `worker1` en
`10.23.0.11`.

Entre los dos nodos deben estar abiertos estos puertos:

| Puerto | Uso |
|---|---|
| TCP 6443 | API server |
| TCP 10250 | kubelet (`kubectl logs` y `kubectl exec`) |
| UDP 8472 | Túnel VXLAN de Cilium |
| TCP 4240 | Comprobación de salud entre agentes de Cilium |
| TCP 30000-32767 | NodePort, también desde el anfitrión |

## 2. Clúster (integrante 2)

| Tema | Valor | Origen |
|---|---|---|
| Nombres de los nodos | `cp` y `worker1` | Enunciado |
| kubeadm, kubelet y kubectl | 1.34.13 (paquete `1.34.13-1.1`), con `apt-mark hold` | 1.34 por el enunciado; 1.34.13 es el último parche publicado |
| Runtime | `containerd.io` 2.3.6 del repositorio de Docker, retenido con `apt-mark hold`; socket `unix:///run/containerd/containerd.sock`, `SystemdCgroup = true`, imagen pause 3.10.1 | Enunciado; versión instalada por `scripts/instalar-nodo.sh` |
| Punto de entrada del API | `k8scp:6443`, con `k8scp` en `/etc/hosts` de los dos nodos apuntando a la IP de `cp` | Enunciado |
| Red de pods | `192.168.0.0/16`; cada nodo recibe un `/24` | Enunciado |
| Red de Services | `10.96.0.0/12`, la de kubeadm por defecto | Propuesta |
| Dominio interno | `cluster.local` | Propuesta |
| CNI | Cilium 1.20.5, instalado con cilium-cli v0.20.3 | Enunciado; versión propuesta |
| Reparto de IP | `ipam.mode=kubernetes`: Cilium usa el rango que Kubernetes asigna a cada nodo | Propuesta |
| Tráfico entre nodos | Túnel VXLAN | Propuesta |
| Services y NodePort | kube-proxy, sin el reemplazo de Cilium | Propuesta |

Cilium 1.20 está probado oficialmente con Kubernetes 1.33 a 1.36
([tabla de compatibilidad](https://docs.cilium.io/en/v1.20/network/kubernetes/compatibility/)).

Lo que el clúster necesita que `scripts/instalar-nodo.sh` deje listo:

- `k8scp` en `/etc/hosts`, antes del `init` y del `join`.
- El paquete `cri-tools`. Instalar kubeadm 1.34.13 no lo trae, y sin `crictl` no hay forma de ver los
  contenedores cuando el API server no responde.
- containerd y kubelet habilitados al arranque. Antes del `init` o del `join` el kubelet se reinicia cada pocos
  segundos, porque todavía no tiene configuración: es normal.

Pendiente: comparar estas versiones con la guía de instalación vista en clase, que no está en el repositorio.

## 3. Despliegue (integrante 3)

Pendiente: servicio, imagen y versión, namespace, puerto NodePort y criterios de prueba.

El clúster pone estas condiciones:

- El NodePort debe estar entre 30000 y 32767.
- El taint `node-role.kubernetes.io/control-plane:NoSchedule` queda puesto al terminar `kubeadm init`. Quitarlo es
  parte del despliegue.

## 4. Reglas de trabajo sobre el clúster

- Una sola persona cambia el clúster a la vez. `init`, `join`, `reset`, `drain` y los reinicios se avisan antes.
- El kubeconfig de administrador no se sube al repositorio ni se manda por chat.
- Los tokens y hashes se borran de cualquier salida antes de guardarla
  ([cómo hacerlo](bootstrap.md#8-guardar-evidencia-sin-credenciales)).
