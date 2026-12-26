# Inicialización del clúster

Pasos para pasar de dos máquinas preparadas a un clúster con `cp` y `worker1` en `Ready`. Todos los comandos se
corren desde la carpeta `practica4/`.

## Índice

1. [Antes de empezar](#1-antes-de-empezar)
2. [kubeadm init en cp](#2-kubeadm-init-en-cp)
3. [kubectl para un usuario sin root](#3-kubectl-para-un-usuario-sin-root)
4. [Cilium](#4-cilium)
5. [kubeadm join en worker1](#5-kubeadm-join-en-worker1)
6. [Verificación](#6-verificación)
7. [Token vencido](#7-token-vencido)
8. [Guardar evidencia sin credenciales](#8-guardar-evidencia-sin-credenciales)
9. [Si algo falla](#9-si-algo-falla)

## 1. Antes de empezar

Los dos nodos ya pasaron por `scripts/instalar-nodo.sh`. En cada uno:

```bash
getent hosts k8scp               # la IP de cp, en los dos nodos
kubeadm version -o short         # v1.34.13
apt-mark showhold                # kubeadm, kubectl y kubelet
swapon --show                    # no imprime nada
sudo cat /sys/class/dmi/id/product_uuid   # distinto en cada nodo
```

En `cp`, además, se valida la configuración y se corren las comprobaciones previas. Ninguno de los dos comandos
crea el clúster; el segundo también descarga las imágenes del control plane.

```bash
kubeadm config validate --config kubeadm/kubeadm-config.yaml
sudo kubeadm init phase preflight --config kubeadm/kubeadm-config.yaml
```

Si `cp` tiene más de una tarjeta de red, hay que fijar `localAPIEndpoint.advertiseAddress` en
[`kubeadm-config.yaml`](../kubeadm/kubeadm-config.yaml). Si no, kubeadm anuncia la IP de la tarjeta que tiene la
ruta por defecto, que puede no ser la que ve `worker1`.

## 2. kubeadm init en cp

```bash
sudo kubeadm init --config kubeadm/kubeadm-config.yaml
```

Qué hace, en orden: comprueba el nodo, crea la CA y los certificados en `/etc/kubernetes/pki`, escribe los
kubeconfig, arranca el kubelet, escribe los cuatro manifiestos en `/etc/kubernetes/manifests` para que el kubelet
levante el control plane, pone la etiqueta y el taint de control plane, crea un token de unión e instala CoreDNS y
kube-proxy.

La salida contiene un token válido por 24 horas: no se guarda tal cual en el repositorio.

## 3. kubectl para un usuario sin root

En `cp`, con el usuario normal:

```bash
mkdir -p "$HOME/.kube"
sudo cp -i /etc/kubernetes/admin.conf "$HOME/.kube/config"
sudo chown "$(id -u):$(id -g)" "$HOME/.kube/config"
chmod 600 "$HOME/.kube/config"
```

En este punto es normal ver `cp` en `NotReady` y los dos pods de CoreDNS en `Pending`: todavía no hay red de pods.

```bash
kubectl get node cp -o jsonpath='{.status.conditions[?(@.type=="Ready")].message}{"\n"}'
# container runtime network not ready: ... cni plugin not initialized
```

## 4. Cilium

En `cp`, con el usuario normal (sin `sudo`):

```bash
scripts/instalar-cilium.sh
```

El script descarga la CLI de Cilium, comprueba su suma SHA-256, instala la versión 1.20.5 con
[`cilium-values.yaml`](../kubeadm/cilium-values.yaml) y espera a que esté lista. Se puede repetir. El equivalente a
mano, con la CLI ya instalada:

```bash
cilium install --version 1.20.5 --values kubeadm/cilium-values.yaml
cilium status --wait
```

Al terminar, `cp` pasa a `Ready` y CoreDNS arranca.

## 5. kubeadm join en worker1

El comando aparece al final de `kubeadm init`. También se puede pedir en `cp`:

```bash
sudo kubeadm token create --print-join-command
```

En `worker1`:

```bash
sudo kubeadm join k8scp:6443 --token <token> --discovery-token-ca-cert-hash sha256:<hash>
```

- **El token** permite al nodo nuevo identificarse ante el clúster. Dura 24 horas.
- **El hash** es la huella de la clave pública de la CA. Con él, `worker1` comprueba que habla con el clúster
  correcto y no con otro que haya tomado su dirección. No cambia mientras no cambie la CA.

`worker1` aparece primero en `NotReady`, mientras descarga la imagen de Cilium, y después en `Ready`.

## 6. Verificación

```bash
kubectl get nodes -o wide
kubectl get nodes -o custom-columns=NODO:.metadata.name,PODCIDR:.spec.podCIDR   # dentro de 192.168.0.0/16
cilium status
scripts/mapa-componentes.sh      # en cp y también en worker1
```

`worker1` muestra `<none>` en la columna `ROLES`. Es normal: kubeadm solo etiqueta al control plane.

DNS y red entre nodos, desde un pod:

```bash
kubectl run prueba --image=busybox:1.37 --restart=Never --command -- sleep 600
kubectl wait pod/prueba --for=condition=Ready --timeout=90s
kubectl exec prueba -- nslookup kubernetes.default.svc.cluster.local
kubectl delete pod prueba --now
```

## 7. Token vencido

Los tokens duran 24 horas. Con uno vencido, `kubeadm join` se queda esperando y con `-v=5` repite:

```text
could not find a JWS signature in the cluster-info ConfigMap for token ID "..."
```

No hace falta tocar el clúster ni el nodo. En `cp` se genera otro y se usa el comando completo que imprime:

```bash
sudo kubeadm token list                         # los vigentes y cuándo vencen
sudo kubeadm token create --print-join-command
```

Si solo falta el hash, se calcula a partir de la CA:

```bash
openssl x509 -pubkey -in /etc/kubernetes/pki/ca.crt | openssl pkey -pubin -outform der | sha256sum
```

## 8. Guardar evidencia sin credenciales

Este filtro borra los tokens, los hashes y el `certificate-key` de cualquier salida antes de guardarla en
`docs/evidencias/`:

```bash
sed -E 's/[a-z0-9]{6}\.[a-z0-9]{16}/<token>/g; s/sha256:[0-9a-f]{64}/sha256:<hash>/g; s/\b[0-9a-f]{64}\b/<clave>/g'
```

[`scripts/evidencia-bootstrap.sh`](../scripts/evidencia-bootstrap.sh) ya lo aplica. Se corre en `cp` cuando
`worker1` está unido: ejecuta los comandos de la sección 6, incluida la prueba de DNS con un pod que borra al
final, y guarda cada salida filtrada en `docs/evidencias/bootstrap/`, en archivos Markdown con cada comando y su
salida en un bloque de código. Termina con código 1 si algo falló. La salida de `worker1` se toma en `worker1` con
`scripts/mapa-componentes.sh mapa-worker1.md` y se copia a la misma carpeta.

No se suben `admin.conf`, `super-admin.conf`, `~/.kube/config`, nada de `/etc/kubernetes/pki` ni el
`certificate-key`. El [`.gitignore`](../.gitignore) de la carpeta los excluye, pero igual hay que revisar
`git diff --cached` antes de cada commit.

## 9. Si algo falla

| Síntoma | Causa probable | Qué revisar |
|---|---|---|
| `init` o `join` fallan en `[preflight]` | `ip_forward` en 0, containerd detenido o un puerto ocupado | El mensaje nombra la comprobación; se corrige en `instalar-nodo.sh`, no con `--ignore-preflight-errors` |
| El kubelet se reinicia con `running with swap on is not supported` | Swap activo. kubeadm solo avisa con un `WARNING`; el que no arranca es el kubelet | `swapon --show` y `/etc/fstab` |
| `init` no encuentra `k8scp` | Falta el alias en `/etc/hosts` | `getent hosts k8scp` |
| `init` espera al control plane y termina con error | Algún contenedor del control plane no arranca | `sudo crictl ps -a` y `sudo crictl logs <id>`; `sudo journalctl -u kubelet -n 50` |
| `join` se queda esperando | Token vencido, alias equivocado o puerto 6443 cerrado | `curl -k https://k8scp:6443/livez` desde `worker1` |
| `cp` sigue en `NotReady` después de Cilium | El agente no arrancó | `kubectl -n kube-system get pods -l k8s-app=cilium -o wide` y `kubectl -n kube-system logs ds/cilium` |

`kubeadm reset` borra el nodo del clúster y, en `cp`, también etcd. No se usa sin avisar al grupo y sin guardar
antes la salida que muestra la falla.
