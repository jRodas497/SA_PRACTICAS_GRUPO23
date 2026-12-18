# Matriz de decisiones técnicas

## Resumen

| Decisión | Elegido | Alternativa descartada | Motivo |
|---|---|---|---|
| Punto de entrada del API | Alias `k8scp:6443` | La IP de `cp` | El nombre queda en certificados y kubeconfig; la IP puede cambiar ([detalle](#por-qué-se-usa-el-alias-k8scp-y-no-la-ip-del-cp)) |
| Instalación de Cilium | CLI con un archivo de valores | Helm | La CLI ya trae el chart, y además comprueba el estado con `cilium status`. El archivo de valores sirve igual con Helm |
| Reparto de IP a los pods | `ipam.mode=kubernetes` | `cluster-pool`, el de Cilium por defecto | `cluster-pool` no lee `podSubnet`: usaría `10.0.0.0/8`, que no cumple el enunciado y choca con la red de Services |
| Tráfico entre nodos | Túnel VXLAN | Enrutamiento nativo | Funciona en cualquier red virtual sin agregar rutas |
| Services y NodePort | kube-proxy | Reemplazo de kube-proxy de Cilium | Es lo que instala kubeadm y lo que sigue la guía de Cilium para kubeadm. Menos piezas distintas que explicar |
| Envoy y Hubble de Cilium | Sin DaemonSet de Envoy y sin Hubble | Valores por defecto | La práctica no usa políticas de capa 7 ni observabilidad de red, y `worker1` tiene 2 GB |
| Réplicas del control plane | Una | Tres | El enunciado pide dos nodos. No hay alta disponibilidad: si `cp` se apaga, no hay API |

## ¿Por qué se usa el alias k8scp y no la IP del cp?

Porque `controlPlaneEndpoint` queda escrito en muchos lugares al crear el clúster, y un nombre se puede apuntar a
otra dirección sin reescribirlos. Con `controlPlaneEndpoint: k8scp:6443`, kubeadm usa el alias en:

- el certificado del API server, como nombre válido (`DNS:k8scp`);
- `admin.conf`, y por lo tanto el `~/.kube/config` de cada persona;
- el `kubelet.conf` de `worker1`;
- la configuración de kube-proxy;
- el ConfigMap `cluster-info`, que lee cada nodo nuevo al hacer `kubeadm join`.

Qué se gana:

1. **Si cambia la IP, `worker1` y los kubeconfig no se tocan.** Se corrige `/etc/hosts` en cada máquina. El
   certificado sigue siendo válido, porque el nombre es el mismo.
2. **Se puede crecer.** Para agregar más nodos de control, `k8scp` pasa a apuntar a un balanceador. kubeadm no
   permite convertir en alta disponibilidad un clúster de un solo control plane creado sin `controlPlaneEndpoint`
   ([documentación](https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/create-cluster-kubeadm/#considerations-about-apiserver-advertise-address-and-controlplaneendpoint)).

Qué no resuelve:

- **No da alta disponibilidad.** Es un nombre para una sola máquina: si `cp` se apaga, `k8scp` no responde.
- **Cambiar la IP de `cp` no es solo editar `/etc/hosts`.** Dentro de `cp`, kubeadm deja la IP en `kubelet.conf`,
  `controller-manager.conf` y `scheduler.conf`, en los manifiestos de etcd y del API server, y en los certificados
  de ambos. Eso sí hay que regenerarlo. Por eso las máquinas usan IP fija.
- **El alias debe existir en cada máquina que use el clúster**, incluido el equipo anfitrión si corre `kubectl`.

Verificación:

```bash
sudo grep server: /etc/kubernetes/*.conf
sudo openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -ext subjectAltName
kubectl -n kube-public get configmap cluster-info -o jsonpath='{.data.kubeconfig}' | grep server
```

## ¿Qué pasa con los pods del control plane si se detiene el kubelet del cp?

**Siguen corriendo, pero ya nadie los cuida.** El kubelet no ejecuta los contenedores: se los pide a containerd, que
es otro servicio y sigue activo. etcd, el API server, el scheduler y el controller-manager no se caen, y `kubectl`
responde.

Lo que se pierde es el trabajo del kubelet:

| Función del kubelet | Consecuencia con el kubelet detenido |
|---|---|
| Reportar el estado del nodo | `cp` pasa a `NotReady` cuando el controller-manager lleva unos 50 segundos sin noticias, y recibe los taints `node.kubernetes.io/unreachable` |
| Recrear los pods estáticos | Si un contenedor del control plane termina, no vuelve a arrancar |
| Leer `/etc/kubernetes/manifests` | Cambiar, quitar o agregar un manifiesto no tiene efecto |
| Actualizar el estado de los pods | `kubectl get pods` muestra la última información que recibió, que puede ser falsa |
| Arrancar los pods al encender la máquina | Si `cp` se reinicia con el kubelet deshabilitado, el control plane no vuelve |

Los pods del control plane no se desalojan aunque `cp` siga en `NotReady`, porque toleran todos los taints
`NoExecute`. Los de aplicaciones que corrían en `cp` salen de los Services al pasar a `NotReady` y se marcan para
desalojo a los 5 minutos.

Resultado del ensayo del 16/12 (dos máquinas virtuales desechables, Kubernetes 1.34.13):

| Momento | Observado |
|---|---|
| Kubelet de `cp` detenido | Los cuatro contenedores siguen en `crictl ps`; `kubectl get --raw /readyz` responde `ok` |
| A los 45 s | `cp` en `NotReady`: `Kubelet stopped posting node status`. El API sigue aceptando cambios |
| Se detiene el contenedor del scheduler | A los 40 s sigue en `Exited`. `kubectl get pods` todavía dice `Running` |
| Kubelet iniciado | `cp` vuelve a `Ready` y el scheduler se recrea en 1 segundo |
| La misma prueba con el kubelet activo | El kubelet recrea el scheduler en 17 segundos |

Cómo se repite la prueba: [runbook del control plane](runbook-control-plane.md#4-kubelet-de-cp-detenido).
