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

Las dos fallas se provocaron el 18/12/2026 en el ensayo local del integrante 2, un clúster con la misma configuración
(kubeadm 1.34.13, containerd 2.3.6, Cilium) pero en la red `10.23.0.0/24`. Los tiempos y mensajes de abajo salen de
ese ensayo: [fallas.md](evidencias/ensayo-local-20261218/fallas.md), secciones 1 y 3.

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

- El nodo pasa a `NotReady` en `kubectl get nodes`. El control plane espera unos 50 segundos sin noticias (`node-monitor-grace-period`) antes de marcarlo; en el ensayo, worker1 pasó a `NotReady` a los 47 s.
- Los contenedores que ya estaban corriendo siguen corriendo, porque los mantiene containerd y no el kubelet.
- No se crean, actualizan ni reinician pods en ese nodo.
- Si sigue caído, los pods de un Deployment se reprograman en otro nodo. La tolerancia por defecto es de 300 segundos (`tolerationSeconds: 300` para `node.kubernetes.io/unreachable`, que Kubernetes agrega a cada pod). En el ensayo no se llegó a medir: el kubelet se encendió antes. Se ve en cualquier pod con `kubectl get pod <pod> -o jsonpath='{.spec.tolerations}'`.
- En el ensayo, los pods de worker1 siguieron atendiendo: el NodePort respondió 6/6 por las dos IPs, y 8 s después de `NotReady` el EndpointSlice todavía los listaba.

### Cómo confirmarlo

Desde `cp`:

```bash
kubectl get nodes
kubectl describe node worker1     # sección Conditions y eventos
kubectl get pods -A -o wide
```

En la descripción del nodo las condiciones quedan en `Unknown`, con un mensaje de que el kubelet dejó de reportar. En el ensayo el nodo recibió los taints `node.kubernetes.io/unreachable:NoExecute` y `:NoSchedule`, que el controlador de nodos pone justamente cuando la condición `Ready` está en `Unknown`. Al encender el kubelet, el nodo volvió a `Ready` de inmediato, y los taints se quitaron poco después.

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
| Solo containerd | containerd ya usa `false` y el kubelet sigue con `systemd`. En el ensayo, durante los 25 s observados, un pod nuevo arrancó bien y no hubo eventos `FailedCreatePodSandBox` |
| containerd y kubelet | El kubelet toma `cgroupfs` de containerd. El nodo sigue `Ready`, pero **todos los pods del nodo se reinician** (el contador de reinicios sube), los pods con `restartPolicy: Never` quedan en `Error` y los cgroups pasan de `kubepods.slice` a `/sys/fs/cgroup/kubepods/`. Puede parecer que todo funciona, pero ya no es la configuración pedida |

Los contenedores que ya estaban creados siguen corriendo. El efecto visible aparece al reiniciar el kubelet, no al cambiar el archivo ni al reiniciar solo containerd. Al corregir, el nodo vuelve a `systemd` y sus pods se reinician una vez más.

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

Un nodo `NotReady` casi siempre me manda primero a `systemctl` y `journalctl`. La falla de cgroups es más difícil porque puede no verse enseguida, así que aprendí a comparar el archivo, la configuración combinada y lo que el servicio está usando. Las dos fallas se provocaron en el ensayo del 18/12 y se comportaron como se describe aquí. La sorpresa fue la de cgroups: no rompe nada hasta reiniciar el kubelet, y entonces todo el nodo cambia de driver sin dejar de estar `Ready`.
