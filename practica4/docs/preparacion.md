# Preparación de las máquinas y los nodos

## Índice

- [Introducción](#introducción)
- [Qué se necesita en el anfitrión](#qué-se-necesita-en-el-anfitrión)
- [Paso 1: llave y contraseña](#paso-1-llave-y-contraseña)
- [Paso 2: crear las máquinas](#paso-2-crear-las-máquinas)
- [Paso 3: preparar los nodos](#paso-3-preparar-los-nodos)
- [Apagar, encender y snapshots](#apagar-encender-y-snapshots)
- [Huella de recursos](#huella-de-recursos)
- [Supuestos](#supuestos)
- [Decisiones de esta parte](#decisiones-de-esta-parte)
- [Alternativas de virtualización](#alternativas-de-virtualización)
- [Qué se descargó de antemano](#qué-se-descargó-de-antemano)
- [Propuesta para más adelante: sumar worker2](#propuesta-para-más-adelante-sumar-worker2)
- [Conclusiones](#conclusiones)

## Introducción

Aquí explico cómo volver a armar desde cero las dos máquinas virtuales y dejarlas listas para `kubeadm`. Los comandos se ejecutan en el anfitrión, dentro de la carpeta `practica4`.

| Archivo | Para qué sirve |
|---|---|
| `scripts/crear-vms.sh` | Crea la red, el pool, los discos y las dos máquinas, y las comprueba |
| `vm/red-k8s.xml` | Definición de la red NAT |
| `vm/cloud-init/` | Plantillas de usuario, identidad y red (sin contraseñas ni llaves) |
| `scripts/instalar-nodo.sh` | Prepara cada nodo: swap, kernel, containerd y paquetes de Kubernetes |

## Qué se necesita en el anfitrión

```bash
sudo apt-get install -y qemu-system-x86 qemu-utils libvirt-daemon-system \
  libvirt-clients virtinst cloud-image-utils curl
sudo usermod -aG libvirt "$USER"
```

Después de agregarse al grupo hay que **cerrar la sesión y volver a entrar**. Se comprueba así:

```bash
ls -l /dev/kvm
virsh -c qemu:///system list --all
```

## Paso 1: llave y contraseña

La llave y el hash de la contraseña se quedan en el anfitrión, nunca en el repositorio.

```bash
ssh-keygen -t ed25519 -f ~/.ssh/p4_vm
(umask 077; openssl passwd -6 > ~/.p4_vm_hash)
```

`openssl` pide la contraseña y guarda solo su hash. Si a la llave se le pone frase de paso, hay que cargarla antes con `ssh-add ~/.ssh/p4_vm`, porque el script entra a las máquinas sin preguntar nada.

## Paso 2: crear las máquinas

```bash
bash scripts/crear-vms.sh
```

El script:

1. Revisa herramientas, KVM y permisos.
2. Crea la red `red-k8s` si no existe, y se detiene si el rango choca con una ruta.
3. Crea el pool `p4-k8s`.
4. Descarga la imagen de Ubuntu 24.04, verifica la firma y el SHA256, y la sube al pool.
5. Crea `cp` y `worker1` con su disco de cloud-init.
6. Prueba SSH, ping, DNS, internet e identidades.

Se puede ejecutar varias veces: lo que ya existe no se vuelve a crear. Algunos valores se pueden cambiar con variables, por ejemplo `VM_USUARIO=otro` o `LLAVE_PRIVADA=/ruta/llave`.

## Paso 3: preparar los nodos

```bash
for ip in 10.77.0.10 10.77.0.11; do
  scp -i ~/.ssh/p4_vm -o StrictHostKeyChecking=accept-new scripts/instalar-nodo.sh mnl@$ip:
  ssh -i ~/.ssh/p4_vm mnl@$ip 'sudo bash instalar-nodo.sh 10.77.0.10'
done
```

El argumento es la IP de `cp` (también se puede pasar con la variable `CP_IP`). El script no ejecuta `kubeadm init` ni `kubeadm join`.

Si se borran y se vuelven a crear las máquinas, SSH va a quejarse de que cambió la llave del host. Se quita la anterior con `ssh-keygen -R 10.77.0.10` y `ssh-keygen -R 10.77.0.11`.

## Apagar, encender y snapshots

```bash
virsh -c qemu:///system shutdown cp
virsh -c qemu:///system shutdown worker1
virsh -c qemu:///system start cp
virsh -c qemu:///system start worker1
```

Las dos tienen inicio automático, así que arrancan junto con el anfitrión. Si no se quiere eso: `virsh -c qemu:///system autostart --disable cp` (igual para `worker1`).

Con las máquinas apagadas guardé un snapshot de cada una, llamado `nodos-base`, con los nodos preparados y sin clúster:

```bash
virsh -c qemu:///system snapshot-create-as cp nodos-base
virsh -c qemu:///system snapshot-list cp
```

Para volver a ese punto se usa `virsh -c qemu:///system snapshot-revert cp nodos-base`. **Esto borra todo lo hecho después**, incluido el clúster, y hay que revertir las dos máquinas juntas.

## Huella de recursos

| Recurso | cp | worker1 | Total asignado |
|---|---|---|---|
| vCPU | 2 | 2 | 4 |
| Memoria | 4 GB | 2 GB | 6 GB |
| Disco virtual | 20 GB | 20 GB | 40 GB |

Lo que ocupaban de verdad, recién preparadas y sin clúster:

| Elemento | Ocupado |
|---|---|
| Disco de `cp` en el anfitrión (con las imágenes del control plane) | 1.6 GiB |
| Disco de `worker1` en el anfitrión | 1.1 GiB |
| Imagen base en el pool | 580 MiB |
| Copia descargada en `~/.cache/p4-vms` | 580 MiB |
| Memoria de los dos procesos de QEMU | cerca de 1.6 GiB |

Esos números van a subir bastante cuando el clúster esté funcionando.

## Supuestos

- Anfitrión x86_64 con Linux, virtualización activada y KVM.
- Al menos 8 GB de memoria disponible y 50 GB de disco libre.
- Acceso a internet desde el anfitrión y las máquinas.
- El rango `10.77.0.0/24` está libre.
- El usuario pertenece al grupo `libvirt`.
- En el anfitrión donde lo probé ya había Docker y la red NAT salió a internet sin cambios. En otro equipo, un firewall podría bloquearla.

## Decisiones de esta parte

### Imagen cloud en vez de la ISO

Usé la imagen cloud oficial de Ubuntu Server 24.04 (`release-20261213`) porque ya viene instalada y se configura con cloud-init. Con la ISO habría tenido que pasar por el instalador dos veces a mano. Así la creación queda escrita en un script, se puede repetir y cada máquina genera su propia identidad en el primer arranque.

Lo que cambia respecto a una instalación con ISO: el particionado es distinto y no trae swap. Por eso el script igual revisa `fstab`, por si se usa en una máquina que sí lo tenga.

### QEMU con KVM

Es lo que pide la práctica y en Linux es lo más directo: KVM usa la virtualización del procesador, y libvirt maneja la red, los discos y el inicio automático desde la terminal.

### Versiones fijas

| Componente | Versión | Motivo |
|---|---|---|
| Kubernetes | 1.34.13 | La 1.34 la pide la práctica; es el parche más nuevo que había en `pkgs.k8s.io` |
| containerd.io | 2.3.6 | Rama con soporte extendido; la documentación de containerd pide 2.0.6 o superior para Kubernetes 1.34 |

Fuentes: [instalar kubeadm](https://v1-34.docs.kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/), [runtimes de contenedores](https://v1-34.docs.kubernetes.io/docs/setup/production-environment/container-runtimes/), [versiones de containerd](https://github.com/containerd/containerd/blob/main/RELEASES.md) e [instalación de containerd](https://github.com/containerd/containerd/blob/main/docs/getting-started.md).

## Alternativas de virtualización

Quien no pueda usar KVM, por ejemplo en Windows, puede usar:

| Opción | Cómo se adaptaría |
|---|---|
| VirtualBox | Crear las dos máquinas a mano con los mismos recursos, una red NAT compartida e IP fijas |
| Hyper-V | Igual, con un conmutador virtual con NAT |
| Multipass | `multipass launch 24.04` con nombre, CPU, memoria y disco; hay que revisar cómo fijar las IP |

`crear-vms.sh` solo sirve con libvirt. `instalar-nodo.sh` debería funcionar en cualquiera de ellas porque solo depende de que la máquina tenga Ubuntu 24.04, pero **no se probó fuera de QEMU**: el grupo solo usó QEMU/KVM, así que en otro hipervisor es un supuesto sin comprobar.

Siempre con `kubeadm`: no sirven kind, minikube, k3s ni MicroK8s.

## Qué se descargó de antemano

| Dónde | Qué |
|---|---|
| Anfitrión | La imagen cloud de Ubuntu |
| `cp` y `worker1` | containerd, kubeadm, kubelet, kubectl y cri-tools |
| Solo `cp` | Las imágenes de kube-apiserver, kube-controller-manager, kube-scheduler, kube-proxy, etcd, CoreDNS y pause |

Todavía se necesita internet para las imágenes de Cilium, la de la aplicación y las que `worker1` baja al unirse.

## Propuesta para más adelante: sumar worker2

Esto **no forma parte de lo que está montado**; es una idea para una fase posterior.

1. Antes de ampliar, guardar un snapshot o una copia de los discos con el clúster de dos nodos.
2. Comprobar que el anfitrión tenga 2 GB de memoria y 20 GB de disco más. Con 14 GiB en total, habría que cerrar otros programas.
3. Agregar una línea a la lista `NODOS` de `crear-vms.sh`: `"worker2 10.77.0.12 52:54:00:77:00:12 2048 2"`.
4. Ejecutar `bash scripts/crear-vms.sh`; las máquinas que ya existen no se tocan.
5. Preparar solo el nodo nuevo con `instalar-nodo.sh 10.77.0.10`.
6. En `cp`, generar el comando de unión con `kubeadm token create --print-join-command` y ejecutarlo en `worker2`. El token no se guarda en el repositorio.

No conviene clonar `worker1`, porque ya estará unido al clúster y se copiarían su identidad y sus certificados.

Con un worker más habría más capacidad, pero **no sería un clúster de alta disponibilidad**: seguiría habiendo un solo control plane, un solo etcd y una sola computadora.

## Conclusiones

Con dos scripts se puede rehacer todo el entorno sin instalar nada a mano dentro de las máquinas. Lo que más cuidé fue poder repetirlos sin romper lo que ya estaba y dejar las versiones fijas, para que los dos nodos no terminen distintos.
