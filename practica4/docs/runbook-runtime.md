# Runbook del runtime: kubelet y containerd

## Índice

- [Introducción](#introducción)
- [Antes de tocar nada](#antes-de-tocar-nada)
- [Falla 1: kubelet detenido](#falla-1-kubelet-detenido)
- [Falla 2: cgroups de containerd alterados](#falla-2-cgroups-de-containerd-alterados)
- [Comprobación final](#comprobación-final)
- [Conclusiones](#conclusiones)

## Introducción

Aquí dejo cómo reconocer, comprobar y corregir dos fallas que afectan a un nodo. Los comandos `kubectl` se ejecutan en `cp` cuando el clúster ya exista; el resto se ejecuta dentro del nodo afectado, entrando por SSH:

```bash
ssh -i ~/.ssh/p4_vm mnl@10.77.0.11   # worker1
ssh -i ~/.ssh/p4_vm mnl@10.77.0.10   # cp
```

Todavía no he provocado estas fallas en un clúster funcionando. Por eso los tiempos y lo que se ve desde `kubectl` están marcados como **[CONFIRMAR]**.

## Antes de tocar nada

Con los nodos sanos guardo una copia de las configuraciones, para tener a qué volver:

```bash
sudo cp -p /etc/containerd/config.toml /etc/containerd/config.toml.bueno
# Este archivo solo existe después de kubeadm init o join
sudo cp -p /var/lib/kubelet/config.yaml /var/lib/kubelet/config.yaml.bueno
```

También anoto cómo se ve un nodo sano: `systemctl is-active containerd kubelet`, `sudo crictl ps` y `kubectl get nodes -o wide`.

Los snapshots `nodos-base` de libvirt son de antes de crear el clúster, así que **no sirven para recuperar un nodo que ya está unido**: volver a ellos borraría la unión.

## Falla 1: kubelet detenido

### Síntoma

- El nodo pasa a `NotReady` en `kubectl get nodes`. Según la documentación, el control plane espera 50 segundos sin noticias (`node-monitor-grace-period`) antes de marcarlo. **[CONFIRMAR]**
- Los contenedores que ya estaban corriendo siguen corriendo, porque los mantiene containerd y no el kubelet.
- No se crean, actualizan ni reinician pods en ese nodo.
- Si sigue caído, los pods de un Deployment se reprograman en otro nodo. La tolerancia por defecto es de 300 segundos. **[CONFIRMAR]**

### Cómo confirmarlo

Desde `cp`:

```bash
kubectl get nodes
kubectl describe node worker1     # sección Conditions y eventos
kubectl get pods -A -o wide
```

En la descripción del nodo se espera ver las condiciones en `Unknown`, con un mensaje de que el kubelet dejó de reportar. **[CONFIRMAR]**

En el nodo:

```bash
systemctl status kubelet --no-pager
systemctl is-active kubelet
systemctl is-enabled kubelet
sudo journalctl -u kubelet --since "15 min ago" --no-pager | tail -40
sudo crictl ps                    # los contenedores siguen ahí
systemctl is-active containerd    # para descartar que sea el runtime
```

Lo que distingo con `systemctl`:

| Se ve | Significa |
|---|---|
| `inactive (dead)` | Alguien lo detuvo |
| `disabled` | Tampoco arrancará después de reiniciar |
| `masked` | Está bloqueado y `start` no funciona |
| `activating (auto-restart)` | Arranca y se cae; hay que leer el journal |

### Cómo corregirlo

```bash
sudo systemctl unmask kubelet       # solo si estaba masked
sudo systemctl enable --now kubelet
```

Si arranca y se vuelve a caer, reviso en este orden:

1. El error exacto en `sudo journalctl -u kubelet -e --no-pager`.
2. Que containerd esté activo.
3. Que `swapon --show` no devuelva nada.
4. Que `/var/lib/kubelet/config.yaml` no haya cambiado respecto a la copia:

```bash
sudo diff /var/lib/kubelet/config.yaml.bueno /var/lib/kubelet/config.yaml
```

### Cómo revertir con la copia

```bash
sudo cp -p /var/lib/kubelet/config.yaml.bueno /var/lib/kubelet/config.yaml
sudo systemctl restart kubelet
```

## Falla 2: cgroups de containerd alterados

La configuración correcta es `SystemdCgroup = true`. La falla típica es que quede en `false`, con lo que containerd deja de usar systemd para manejar los cgroups.

### Síntoma

En Kubernetes 1.34 el kubelet le pregunta a containerd qué driver usar, e ignora el `cgroupDriver` de su propio archivo. Entonces lo que se nota depende de qué se reinició:

| Qué se reinició después del cambio | Lo que espero ver |
|---|---|
| Nada | Nada todavía: el archivo cambió pero el proceso no |
| Solo containerd | El kubelet sigue pidiendo cgroups de systemd y containerd ya no; pueden fallar los pods nuevos con eventos `FailedCreatePodSandBox` **[CONFIRMAR]** |
| containerd y kubelet | Los dos pasan a `cgroupfs`; puede parecer que todo funciona, pero ya no es la configuración pedida **[CONFIRMAR]** |

Los contenedores que ya estaban creados siguen corriendo, así que la falla puede pasar desapercibida hasta crear un pod nuevo. El momento en que aparece el error está por medir. **[CONFIRMAR]**

Por eso no basta con ver que el nodo esté `Ready`: hay que mirar la configuración efectiva.

### Cómo confirmarlo

En el nodo:

```bash
grep -n SystemdCgroup /etc/containerd/config.toml      # lo que dice el archivo
ls /etc/containerd/conf.d/ 2>/dev/null                 # otros archivos que se importan
sudo containerd config dump | grep -n SystemdCgroup    # archivo más importados
sudo crictl info | grep -i systemdcgroup               # lo que usa el proceso activo
sudo journalctl -u containerd --since "15 min ago" --no-pager | tail -30
sudo journalctl -u kubelet --since "15 min ago" --no-pager | grep -iE "cgroup|sandbox" | tail -20
```

La diferencia importante es que `config dump` lee los archivos y `crictl info` pregunta al containerd que está corriendo. Si no coinciden, falta reiniciar.

Desde `cp`:

```bash
kubectl get pods -A -o wide
kubectl describe pod <pod-con-problema> -n <namespace>    # sección Events
kubectl get events -A --sort-by=.lastTimestamp | tail -20
```

### Cómo corregirlo

Primero guardo la versión alterada, para poder explicar qué cambió:

```bash
sudo cp -p /etc/containerd/config.toml /etc/containerd/config.toml.alterado
```

Luego la corrijo y reinicio los dos servicios, en este orden:

```bash
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sudo systemctl restart containerd
sudo systemctl restart kubelet
```

Si algún pod quedó trabado, lo borro para que su Deployment lo cree de nuevo:

```bash
kubectl delete pod <pod-con-problema> -n <namespace>
```

### Cómo revertir con la copia

Si el archivo tiene más cambios o no sé cuáles fueron:

```bash
sudo diff /etc/containerd/config.toml.bueno /etc/containerd/config.toml
sudo cp -p /etc/containerd/config.toml.bueno /etc/containerd/config.toml
sudo systemctl restart containerd
sudo systemctl restart kubelet
```

Si no hay copia, `scripts/instalar-nodo.sh` vuelve a generar la configuración y guarda la anterior con fecha. Desde el anfitrión, en la carpeta `practica4`:

```bash
scp -i ~/.ssh/p4_vm scripts/instalar-nodo.sh mnl@10.77.0.11:
ssh -i ~/.ssh/p4_vm mnl@10.77.0.11 'sudo bash instalar-nodo.sh 10.77.0.10 && sudo systemctl restart kubelet'
```

## Comprobación final

Después de cualquiera de las dos correcciones:

```bash
systemctl is-active containerd kubelet
sudo crictl info | grep -i systemdcgroup    # debe decir true
kubectl get nodes                           # los dos en Ready
kubectl get pods -A -o wide                 # sin pods en error
```

## Conclusiones

Un nodo `NotReady` casi siempre me manda primero a `systemctl` y `journalctl`. La falla de cgroups es más difícil porque puede no verse enseguida, así que aprendí a comparar el archivo, la configuración combinada y lo que el servicio está usando. Falta provocar las dos fallas con el clúster armado para medir los tiempos y confirmar los mensajes.
