# Evidencia del ensayo local del 18/12/2026

> **No es la evidencia del clúster del grupo** (10.77.0.10 y 10.77.0.11). Es un ensayo completo en dos máquinas
> virtuales de mi computadora, con la red 10.23.0.0/24 y los mismos scripts, manifiestos y versiones del
> repositorio. La evidencia del clúster del grupo se guarda en `docs/evidencias/bootstrap/` con
> [evidencia-bootstrap.sh](../../../scripts/evidencia-bootstrap.sh) cuando esté encendido.

## Qué se probó

El repositorio integrado: `develop` con los PR #33, #34 y #35, más la rama `feature/p4-evidencia`. Todo se armó
desde cero en este orden, con hora de Guatemala:

1. 19:54 a 19:55. Preparar los dos nodos con `scripts/instalar-nodo.sh`.
2. 19:55 a 19:58. `kubeadm init`, Cilium y `kubeadm join`: [instalacion.md](instalacion.md).
3. 19:58 a 20:00. Desplegar `ticketera-demo` con `scripts/desplegar.sh` y reiniciar las dos máquinas. Se revisó
   con `scripts/verificar.sh`; esa evidencia es de la parte de despliegue y no se incluye aquí.
4. 20:01 a 20:09. Seis fallas provocadas una a una, cada una corregida antes de la siguiente: [fallas.md](fallas.md).
5. 21:35. Evidencia del clúster con `scripts/evidencia-bootstrap.sh` en `cp` y `scripts/mapa-componentes.sh` en
   `worker1`: carpeta [bootstrap/](bootstrap/).

## Máquinas

| Nodo | IP | vCPU | RAM | Sistema |
|---|---|---|---|---|
| `cp` | 10.23.0.10 | 2 | 2048 MiB | Ubuntu 24.04.5 LTS, kernel 6.8.0-155 |
| `worker1` | 10.23.0.11 | 2 | 1536 MiB | Ubuntu 24.04.5 LTS, kernel 6.8.0-155 |

Versiones: Kubernetes 1.34.13, containerd 2.3.6, Cilium 1.20.5 con CLI v0.20.3
([bootstrap/versiones.md](bootstrap/versiones.md)).

## Resultados

| Prueba | Resultado | Archivo |
|---|---|---|
| `kubeadm init` | Código 0 en 10 s | [instalacion.md](instalacion.md#1-kubeadm-init-en-cp) |
| Cilium | El primer intento falla porque el nodo aún no tenía `podCIDR`; con la corrección del script, código 0 en 72 s | [instalacion.md](instalacion.md#2-cilium) |
| `kubeadm join` | Código 0 en 1 s; `worker1` `Ready` unos 48 s después | [instalacion.md](instalacion.md#3-kubeadm-join-en-worker1) |
| Nodos y rangos de pods | 2 nodos `Ready`; `cp` 192.168.0.0/24, `worker1` 192.168.1.0/24 | [bootstrap/nodos.md](bootstrap/nodos.md) |
| Pods del clúster | 14 pods `Running` | [bootstrap/pods.md](bootstrap/pods.md) |
| Cilium | OK; 2/2 agentes y el operator listos | [bootstrap/cilium.md](bootstrap/cilium.md) |
| DNS desde un pod | `kubernetes.default.svc.cluster.local` resuelve a 10.96.0.1 | [bootstrap/dns.md](bootstrap/dns.md) |
| Componentes en `cp` | 16 comprobaciones PASA | [bootstrap/mapa-cp.md](bootstrap/mapa-cp.md) |
| Componentes en `worker1` | 7 comprobaciones PASA | [bootstrap/mapa-worker1.md](bootstrap/mapa-worker1.md) |
| Seis fallas provocadas | Todas se reconocen y se corrigen. En la de cgroups, los runbooks esperaban que fallaran los pods nuevos y no fallaron: el cambio se nota al reiniciar el kubelet | [fallas.md](fallas.md) |

## Problemas encontrados

- `instalar-nodo.sh` se detenía en la pregunta de dpkg sobre `/etc/containerd/config.toml` al cambiar el
  containerd de Ubuntu por `containerd.io`. En el ensayo se usó una copia con
  `-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold` en `apt-get`. El archivo del
  repositorio no se cambió: el arreglo queda para el responsable del script.
- `instalar-cilium.sh` fallaba si se corría apenas terminado el init. Ya está corregido en el repositorio.
- `verificar.sh drain` cuenta `Ready,SchedulingDisabled` como un nodo sin `Ready` (falso positivo), y
  `verificar.sh despues-reinicio` corrido pocos segundos después del arranque puede dar por buenos los `Ready` de
  antes del reinicio. El arreglo queda para el responsable del script.

Las salidas están filtradas: los tokens y los hashes aparecen como `<token>` y `<hash>`, y no se incluye ningún
kubeconfig, certificado ni llave.
