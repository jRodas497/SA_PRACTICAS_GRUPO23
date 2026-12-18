# Práctica 4 — Ticketera: clúster propio

Clúster de Kubernetes 1.34 de dos nodos (`cp` y `worker1`) instalado con kubeadm sobre máquinas virtuales
Ubuntu Server 24.04, con containerd como runtime y Cilium como red de pods.

## Clúster

| Archivo | Contenido |
|---|---|
| [kubeadm/kubeadm-config.yaml](kubeadm/kubeadm-config.yaml) | Configuración de `kubeadm init` |
| [kubeadm/cilium-values.yaml](kubeadm/cilium-values.yaml) | Valores de Cilium |
| [scripts/instalar-cilium.sh](scripts/instalar-cilium.sh) | Instala Cilium con su CLI |
| [scripts/mapa-componentes.sh](scripts/mapa-componentes.sh) | Comprueba cada componente y la forma en que corre |

## Primer despliegue

| Archivo | Contenido |
|---|---|
| [manifests/](manifests/) | Namespace `ticketera`, Deployment `ticketera-demo` (nginx, 3 réplicas) y Service NodePort `30080` |
| [scripts/desplegar.sh](scripts/desplegar.sh) | Retira el taint del control plane, aplica los manifiestos y espera el rollout |
| [scripts/verificar.sh](scripts/verificar.sh) | Comprobaciones de solo lectura; guarda la evidencia en `docs/evidencias/` |

```bash
cd practica4
./scripts/desplegar.sh                    # en cp, con el usuario sin root
./scripts/verificar.sh despliegue
```

## Documentos

- [docs/acuerdos.md](docs/acuerdos.md): red, versiones, nombres y puertos.
- [docs/bootstrap.md](docs/bootstrap.md): `kubeadm init`, Cilium, `kubeadm join` y token vencido.
- [docs/mapa-componentes.md](docs/mapa-componentes.md): dónde corre cada componente y cómo se verifica.
- [docs/decisiones.md](docs/decisiones.md): matriz de decisiones técnicas.
- [docs/runbook-control-plane.md](docs/runbook-control-plane.md): fallas del scheduler, de CoreDNS y del kubelet de `cp`.
- [docs/checklist-pruebas.md](docs/checklist-pruebas.md): criterios y procedimiento de despliegue y reinicio.
- [docs/runbook-operacion.md](docs/runbook-operacion.md): los cinco fallos del troubleshooting, drain y preguntas de decisión.
