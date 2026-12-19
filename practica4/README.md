# Práctica 4 — Ticketera: clúster propio

## Índice

1. [Introducción](#introducción)
2. [Topología](#topología)
3. [Máquinas virtuales y nodos](#máquinas-virtuales-y-nodos)
4. [Clúster](#clúster)
5. [Mapa de componentes](#mapa-de-componentes)
6. [Primer despliegue](#primer-despliegue)
7. [Pruebas y evidencias](#pruebas-y-evidencias)
8. [Troubleshooting](#troubleshooting)
9. [Decisiones técnicas](#decisiones-técnicas)
10. [Documentos](#documentos)
11. [Conclusiones](#conclusiones)

## Introducción

Clúster de Kubernetes 1.34 de dos nodos (`cp` y `worker1`) instalado con kubeadm sobre máquinas virtuales
Ubuntu Server 24.04 en QEMU/KVM, con containerd como runtime y Cilium como red de pods. Sobre él se despliega un
servicio de la ticketera (nginx) con 3 réplicas repartidas entre los dos nodos y expuesto con un Service NodePort.

El trabajo cubre la preparación de los nodos con un script repetible, la inicialización con `kubeadm init` y
`kubeadm join`, la persistencia tras reiniciar, el mapa de dónde y cómo corre cada componente, el primer despliegue
y la respuesta ante las fallas del troubleshooting en vivo.

## Topología

![Topología del clúster](docs/topologia.png)

Fuente editable: [docs/topologia.drawio](docs/topologia.drawio).

| Dato | Valor |
|---|---|
| Red de las máquinas | `10.77.0.0/24` (NAT de libvirt), puerta de enlace y DNS `10.77.0.1` |
| `cp` | `10.77.0.10`, 2 vCPU, 4 GB, 20 GB |
| `worker1` | `10.77.0.11`, 2 vCPU, 2 GB, 20 GB |
| Alias del control plane | `k8scp` → `10.77.0.10`, en `/etc/hosts` de los dos nodos |
| Pods | `192.168.0.0/16` (`cp` 192.168.0.0/24, `worker1` 192.168.1.0/24) |
| Services | `10.96.0.0/12` |

## Máquinas virtuales y nodos

| Archivo | Contenido |
|---|---|
| [scripts/crear-vms.sh](scripts/crear-vms.sh) | Crea las dos máquinas en libvirt desde la imagen cloud de Ubuntu |
| [vm/](vm/) | Red `red-k8s.xml` y plantillas de cloud-init, sin contraseñas ni llaves |
| [scripts/instalar-nodo.sh](scripts/instalar-nodo.sh) | Pasos comunes a los dos nodos: paquetes 1.34 retenidos, swap en `fstab`, módulos, sysctl, containerd con `SystemdCgroup = true` y `k8scp` |
| [docs/preparacion.md](docs/preparacion.md) | Cómo reproducir las máquinas y los nodos, recursos y supuestos |
| [docs/inventario-nodos.md](docs/inventario-nodos.md) | Identidad de cada nodo: hostname, MAC y product_uuid distintos |

## Clúster

| Archivo | Contenido |
|---|---|
| [kubeadm/kubeadm-config.yaml](kubeadm/kubeadm-config.yaml) | Configuración de `kubeadm init`: `controlPlaneEndpoint: k8scp:6443` y `podSubnet` |
| [kubeadm/cilium-values.yaml](kubeadm/cilium-values.yaml) | Valores de Cilium |
| [scripts/instalar-cilium.sh](scripts/instalar-cilium.sh) | Instala Cilium con su CLI |
| [scripts/evidencia-bootstrap.sh](scripts/evidencia-bootstrap.sh) | Guarda la evidencia del clúster sin tokens ni claves |
| [docs/bootstrap.md](docs/bootstrap.md) | `kubeadm init`, kubectl sin root, Cilium, `kubeadm join` y token vencido, sin tokens reales |

## Mapa de componentes

[docs/mapa-componentes.md](docs/mapa-componentes.md) indica dónde corre cada componente, de qué forma (pod
estático, servicio de systemd, DaemonSet o Deployment) y con qué comando se verifica.
[scripts/mapa-componentes.sh](scripts/mapa-componentes.sh) hace esas comprobaciones.

La salida del script se tomó en el ensayo local del integrante 2 (red `10.23.0.0/24`, misma configuración del
clúster): [ensayo-local-20261218/bootstrap/](docs/evidencias/ensayo-local-20261218/bootstrap/). En el clúster del
grupo no se llegó a tomar. Lo que sí está en las evidencias del clúster del grupo es la lista de pods de
`kube-system` con el nodo donde corre cada uno, antes y después del reinicio, en los archivos `02-kube-system.txt`.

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

- **Reparto:** `topologySpreadConstraints` por hostname con `maxSkew: 1` deja 2 réplicas en un nodo y 1 en el otro.
  `nodeTaintsPolicy: Honor` saca del cálculo a los nodos con taints que el pod no tolera, como un nodo acordonado
  por drain.
- **Service:** `externalTrafficPolicy: Cluster`, así que la IP de cualquiera de los dos nodos responde aunque no
  tenga una réplica propia. La respuesta HTTP dice qué pod y qué nodo atendieron.
- **Taint del control plane:** kubeadm deja `node-role.kubernetes.io/control-plane:NoSchedule` en `cp` para que el
  scheduler no le asigne pods normales. `desplegar.sh` lo retira para que `cp` también reciba réplicas. Los pods
  estáticos del control plane no dependen de ese taint, porque los arranca el kubelet sin pasar por el scheduler.

## Pruebas y evidencias

Detalle y análisis en [docs/checklist-pruebas.md](docs/checklist-pruebas.md). Todas las pruebas del clúster del grupo
salieron OK:

| Prueba | Fecha (CST) | Resultado | Evidencia |
|---|---|---|---|
| Nodos preparados y preflight | Antes de `kubeadm init` | Los dos nodos con la configuración pedida, también después de reiniciar | [nodos-base/](docs/evidencias/nodos-base/README.md) |
| Despliegue | 18/12/2026 00:22 | 2 nodos Ready, 3/3 réplicas (cp=1, worker1=2), NodePort 6/6 en cada IP | [despliegue-20261218-002240](docs/evidencias/despliegue-20261218-002240/resumen.md) |
| Antes del reinicio | 18/12/2026 00:23 | Igual al despliegue | [antes-reinicio-20261218-002304](docs/evidencias/antes-reinicio-20261218-002304/resumen.md) |
| Después de reiniciar las dos máquinas | 18/12/2026 00:27 | Los dos nodos Ready sin intervención manual y todos los pods reiniciados una vez | [despues-reinicio-20261218-002756](docs/evidencias/despues-reinicio-20261218-002756/resumen.md) |
| Drain y uncordon de worker1 | 18/12/2026 00:39 | Las réplicas pasaron a cp sin cortar el servicio y volvieron a repartirse | [drain-20261218-003855](docs/evidencias/drain-20261218-003855/) |

## Troubleshooting

[docs/runbook-operacion.md](docs/runbook-operacion.md) resume los cinco fallos del troubleshooting en vivo: qué pasa,
cómo se diagnostica, cómo se corrige y qué se observó al ensayarlo. El detalle está en
[docs/runbook-runtime.md](docs/runbook-runtime.md) (kubelet y containerd) y
[docs/runbook-control-plane.md](docs/runbook-control-plane.md) (scheduler, CoreDNS y kubelet de `cp`). Los seis
casos se ensayaron en el clúster local del integrante 2
([fallas.md](docs/evidencias/ensayo-local-20261218/fallas.md)), y el drain también en el clúster del grupo.

## Decisiones técnicas

[docs/decisiones.md](docs/decisiones.md) contiene la matriz de decisiones y responde las dos preguntas del
enunciado: por qué se usa el alias `k8scp` y no la IP de `cp`, y qué pasa con los pods del control plane si se detiene
el kubelet de `cp`.

## Documentos

- [docs/acuerdos.md](docs/acuerdos.md): red, versiones, nombres y puertos.
- [docs/preparacion.md](docs/preparacion.md): máquinas virtuales y preparación de los nodos.
- [docs/inventario-nodos.md](docs/inventario-nodos.md): identidad y recursos de cada nodo.
- [docs/bootstrap.md](docs/bootstrap.md): `kubeadm init`, Cilium, `kubeadm join` y token vencido.
- [docs/mapa-componentes.md](docs/mapa-componentes.md): dónde corre cada componente y cómo se verifica.
- [docs/decisiones.md](docs/decisiones.md): matriz de decisiones técnicas.
- [docs/checklist-pruebas.md](docs/checklist-pruebas.md): criterios, procedimiento y resultados de las pruebas.
- [docs/runbook-operacion.md](docs/runbook-operacion.md): los cinco fallos del troubleshooting, drain y preguntas de decisión.
- [docs/runbook-runtime.md](docs/runbook-runtime.md): fallas de kubelet y containerd.
- [docs/runbook-control-plane.md](docs/runbook-control-plane.md): fallas del scheduler, de CoreDNS y del kubelet de `cp`.

## Conclusiones

- **El clúster se recupera solo.** Al reiniciar las dos máquinas, swap, módulos, sysctl, containerd y kubelet
  volvieron con la configuración persistente. El kubelet levantó los pods estáticos del control plane desde
  `/etc/kubernetes/manifests` y los dos nodos volvieron a `Ready` sin que nadie tocara nada. Los pods conservaron
  nombre y nodo, pero cambiaron de IP. Por eso se llega a la aplicación por el Service y no por la IP de un pod.
- **Cada componente tiene un responsable distinto.** El control plane son pods estáticos que mantiene el kubelet;
  kubelet y containerd son servicios de systemd; Cilium y kube-proxy son DaemonSets; CoreDNS es un Deployment.
  Saber eso indica dónde mirar ante cada falla: `systemctl` y `journalctl` para el kubelet,
  `/etc/kubernetes/manifests` para el scheduler, el archivo y la configuración efectiva de containerd para los
  cgroups, y `kubectl` para CoreDNS y el drain.
- **Una falla no siempre corta el servicio.** Con el kubelet detenido o CoreDNS en cero, el NodePort siguió
  respondiendo, porque los contenedores siguen vivos y ese tráfico no usa DNS. La falla de cgroups ni siquiera
  saca al nodo de `Ready`. Hay que comparar la configuración con lo que usan los procesos, no solo mirar el estado.
- **Kubernetes no rebalancea solo.** Tras un drain y `uncordon`, las réplicas se quedan donde están hasta recrearlas
  con `rollout restart`, porque el scheduler solo decide dónde va un pod nuevo.
- **Dos nodos no son alta disponibilidad.** Con un solo control plane, si `cp` cae no hay API ni scheduler, aunque
  los pods de `worker1` sigan atendiendo. El alias `k8scp` deja preparado el camino para sumar más control planes
  detrás de un balanceador sin regenerar certificados.
