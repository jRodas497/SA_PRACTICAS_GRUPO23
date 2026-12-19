# Práctica 4 — Ticketera: clúster propio

Clúster de Kubernetes 1.34 de dos nodos (`cp` y `worker1`) instalado con kubeadm sobre máquinas virtuales
Ubuntu Server 24.04, con containerd como runtime y Cilium como red de pods.

## Máquinas virtuales y nodos

| Archivo | Contenido |
|---|---|
| [scripts/crear-vms.sh](scripts/crear-vms.sh) | Crea la red NAT y las dos máquinas con cloud-init ([vm/](vm/)) |
| [scripts/instalar-nodo.sh](scripts/instalar-nodo.sh) | Prepara cada nodo: swap, módulos, sysctl, containerd, kubeadm y el alias `k8scp` |
| [docs/preparacion.md](docs/preparacion.md) | Cómo volver a armar las máquinas desde cero |
| [docs/inventario-nodos.md](docs/inventario-nodos.md) | Direcciones, identificadores y versiones de cada nodo |
| [docs/runbook-runtime.md](docs/runbook-runtime.md) | Fallas del kubelet y de los cgroups de containerd |
| [docs/topologia.drawio](docs/topologia.drawio) | Diagrama de la topología ([PNG](docs/topologia.png)) |

## Clúster

| Archivo | Contenido |
|---|---|
| [kubeadm/kubeadm-config.yaml](kubeadm/kubeadm-config.yaml) | Configuración de `kubeadm init` |
| [kubeadm/cilium-values.yaml](kubeadm/cilium-values.yaml) | Valores de Cilium |
| [scripts/instalar-cilium.sh](scripts/instalar-cilium.sh) | Instala Cilium con su CLI |
| [scripts/mapa-componentes.sh](scripts/mapa-componentes.sh) | Comprueba cada componente y la forma en que corre |
| [scripts/evidencia-bootstrap.sh](scripts/evidencia-bootstrap.sh) | Guarda la evidencia del clúster sin tokens ni claves |

## Documentos

- [docs/acuerdos.md](docs/acuerdos.md): red, versiones, nombres y puertos.
- [docs/bootstrap.md](docs/bootstrap.md): `kubeadm init`, Cilium, `kubeadm join` y token vencido.
- [docs/mapa-componentes.md](docs/mapa-componentes.md): dónde corre cada componente y cómo se verifica.
- [docs/decisiones.md](docs/decisiones.md): matriz de decisiones técnicas.
- [docs/runbook-control-plane.md](docs/runbook-control-plane.md): fallas del scheduler, de CoreDNS y del kubelet de `cp`.
