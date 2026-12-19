# Instalación del clúster de ensayo: init, Cilium y join

Ensayo local del 18/12/2026, entre las 19:55 y las 19:58 (hora de Guatemala). Las máquinas virtuales usan UTC,
así que dentro de las salidas la hora aparece como 01:55 a 01:58 del 19/12. Los tokens y los hashes ya están
cambiados por `<token>` y `<hash>` con el filtro de [bootstrap.md](../../bootstrap.md#8-guardar-evidencia-sin-credenciales).

## 1. kubeadm init en cp

En `cp`, desde `~/practica4`:

```bash
sudo kubeadm init --config kubeadm/kubeadm-config.yaml
mkdir -p "$HOME/.kube"
sudo cp /etc/kubernetes/admin.conf "$HOME/.kube/config"
sudo chown "$(id -u):$(id -g)" "$HOME/.kube/config"
kubectl get nodes -o wide
```

Resultado: código de salida 0 en 10 s. `cp` queda `NotReady` porque todavía no hay red de pods (CNI).

```text
[init] Using Kubernetes version: v1.34.13
[preflight] Running pre-flight checks
[preflight] Pulling images required for setting up a Kubernetes cluster
[preflight] This might take a minute or two, depending on the speed of your internet connection
[preflight] You can also perform this action beforehand using 'kubeadm config images pull'
[certs] Using certificateDir folder "/etc/kubernetes/pki"
[certs] Generating "ca" certificate and key
[certs] Generating "apiserver" certificate and key
[certs] apiserver serving cert is signed for DNS names [cp k8scp kubernetes kubernetes.default kubernetes.default.svc kubernetes.default.svc.cluster.local] and IPs [10.96.0.1 10.23.0.10]
[certs] Generating "apiserver-kubelet-client" certificate and key
[certs] Generating "front-proxy-ca" certificate and key
[certs] Generating "front-proxy-client" certificate and key
[certs] Generating "etcd/ca" certificate and key
[certs] Generating "etcd/server" certificate and key
[certs] etcd/server serving cert is signed for DNS names [cp localhost] and IPs [10.23.0.10 127.0.0.1 ::1]
[certs] Generating "etcd/peer" certificate and key
[certs] etcd/peer serving cert is signed for DNS names [cp localhost] and IPs [10.23.0.10 127.0.0.1 ::1]
[certs] Generating "etcd/healthcheck-client" certificate and key
[certs] Generating "apiserver-etcd-client" certificate and key
[certs] Generating "sa" key and public key
[kubeconfig] Using kubeconfig folder "/etc/kubernetes"
[kubeconfig] Writing "admin.conf" kubeconfig file
[kubeconfig] Writing "super-admin.conf" kubeconfig file
[kubeconfig] Writing "kubelet.conf" kubeconfig file
[kubeconfig] Writing "controller-manager.conf" kubeconfig file
[kubeconfig] Writing "scheduler.conf" kubeconfig file
[etcd] Creating static Pod manifest for local etcd in "/etc/kubernetes/manifests"
[control-plane] Using manifest folder "/etc/kubernetes/manifests"
[control-plane] Creating static Pod manifest for "kube-apiserver"
[control-plane] Creating static Pod manifest for "kube-controller-manager"
[control-plane] Creating static Pod manifest for "kube-scheduler"
[kubelet-start] Writing kubelet environment file with flags to file "/var/lib/kubelet/kubeadm-flags.env"
[kubelet-start] Writing kubelet configuration to file "/var/lib/kubelet/instance-config.yaml"
[patches] Applied patch of type "application/strategic-merge-patch+json" to target "kubeletconfiguration"
[kubelet-start] Writing kubelet configuration to file "/var/lib/kubelet/config.yaml"
[kubelet-start] Starting the kubelet
[wait-control-plane] Waiting for the kubelet to boot up the control plane as static Pods from directory "/etc/kubernetes/manifests"
[kubelet-check] Waiting for a healthy kubelet at http://127.0.0.1:10248/healthz. This can take up to 4m0s
[kubelet-check] The kubelet is healthy after 689.638µs
[control-plane-check] Waiting for healthy control plane components. This can take up to 4m0s
[control-plane-check] Checking kube-apiserver at https://10.23.0.10:6443/livez
[control-plane-check] Checking kube-controller-manager at https://127.0.0.1:10257/healthz
[control-plane-check] Checking kube-scheduler at https://127.0.0.1:10259/livez
[control-plane-check] kube-controller-manager is healthy after 7.844489ms
[control-plane-check] kube-scheduler is healthy after 10.314892ms
[control-plane-check] kube-apiserver is healthy after 2.001748099s
[upload-config] Storing the configuration used in ConfigMap "kubeadm-config" in the "kube-system" Namespace
[kubelet] Creating a ConfigMap "kubelet-config" in namespace kube-system with the configuration for the kubelets in the cluster
[upload-certs] Skipping phase. Please see --upload-certs
[mark-control-plane] Marking the node cp as control-plane by adding the labels: [node-role.kubernetes.io/control-plane node.kubernetes.io/exclude-from-external-load-balancers]
[mark-control-plane] Marking the node cp as control-plane by adding the taints [node-role.kubernetes.io/control-plane:NoSchedule]
[bootstrap-token] Using token: <token>
[bootstrap-token] Configuring bootstrap tokens, cluster-info ConfigMap, RBAC Roles
[bootstrap-token] Configured RBAC rules to allow Node Bootstrap tokens to get nodes
[bootstrap-token] Configured RBAC rules to allow Node Bootstrap tokens to post CSRs in order for nodes to get long term certificate credentials
[bootstrap-token] Configured RBAC rules to allow the csrapprover controller automatically approve CSRs from a Node Bootstrap Token
[bootstrap-token] Configured RBAC rules to allow certificate rotation for all node client certificates in the cluster
[bootstrap-token] Configured RBAC rules to allow the API server kubelet client certificate to access the kubelet API
[bootstrap-token] Creating the "cluster-info" ConfigMap in the "kube-public" namespace
[kubelet-finalize] Updating "/etc/kubernetes/kubelet.conf" to point to a rotatable kubelet client certificate and key
[addons] Applied essential addon: CoreDNS
[addons] Applied essential addon: kube-proxy

Your Kubernetes control-plane has initialized successfully!

To start using your cluster, you need to run the following as a regular user:

  mkdir -p $HOME/.kube
  sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
  sudo chown $(id -u):$(id -g) $HOME/.kube/config

Alternatively, if you are the root user, you can run:

  export KUBECONFIG=/etc/kubernetes/admin.conf

You should now deploy a pod network to the cluster.
Run "kubectl apply -f [podnetwork].yaml" with one of the options listed at:
  https://kubernetes.io/docs/concepts/cluster-administration/addons/

You can now join any number of control-plane nodes by copying certificate authorities
and service account keys on each node and then running the following as root:

  kubeadm join k8scp:6443 --token <token> \
	--discovery-token-ca-cert-hash sha256:<hash> \
	--control-plane 

Then you can join any number of worker nodes by running the following on each as root:

kubeadm join k8scp:6443 --token <token> \
	--discovery-token-ca-cert-hash sha256:<hash> 
rc=0 en 10 s
NAME   STATUS     ROLES           AGE   VERSION    INTERNAL-IP   EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION      CONTAINER-RUNTIME
cp     NotReady   control-plane   4s    v1.34.13   10.23.0.10    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
```

## 2. Cilium

### Primer intento: falla

`scripts/instalar-cilium.sh` corrido apenas terminó el init, con la versión anterior del script:

```text
Los nodos no tienen podCIDR: falta podSubnet en kubeadm-config.yaml
rc=1 en 0 s
NAME   STATUS     ROLES           AGE   VERSION
cp     NotReady   control-plane   8s    v1.34.13
```

El `podSubnet` sí estaba en `kubeadm-config.yaml`. El problema es que el controller-manager le asigna el rango de
pods al nodo unos segundos después del init, y el script lo revisaba una sola vez. Corrección en
[instalar-cilium.sh](../../../scripts/instalar-cilium.sh): espera hasta 60 s a que el nodo tenga `podCIDR`.

### Segundo intento, con la corrección

```text
== CLI de Cilium v0.20.3
cilium-linux-amd64.tar.gz: OK
== cilium install 1.20.5
ℹ️  Using Cilium version 1.20.5
🔮 Auto-detected cluster name: ticketera-p4
🔮 Auto-detected kube-proxy has been installed
== Esperando a Cilium (la primera vez descarga las imágenes)
    /¯¯\
 /¯¯\__/¯¯\    Cilium:             OK
 \__/¯¯\__/    Operator:           OK
 /¯¯\__/¯¯\    Envoy DaemonSet:    disabled (using embedded mode)
 \__/¯¯\__/    Hubble Relay:       disabled
    \__/       ClusterMesh:        disabled

DaemonSet              cilium                   Desired: 1, Ready: 1/1, Available: 1/1
Deployment             cilium-operator          Desired: 1, Ready: 1/1, Available: 1/1
Containers:            cilium                   Running: 1
                       cilium-operator          Running: 1
                       clustermesh-apiserver    
                       hubble-relay             
Cluster Pods:          2/2 managed by Cilium
Helm chart version:    1.20.5
Image versions         cilium             quay.io/cilium/cilium:v1.20.5@sha256:<hash>: 1
                       cilium-operator    quay.io/cilium/operator-generic:v1.20.5@sha256:<hash>: 1
== Rango de pods por nodo
NODO   PODCIDR
cp     192.168.0.0/24
rc=0 en 72 s
NAME   STATUS   ROLES           AGE    VERSION
cp     Ready    control-plane   103s   v1.34.13
```

Resultado: código de salida 0 en 72 s (incluye la descarga de las imágenes). `cp` pasa a `Ready` con el rango
192.168.0.0/24.

## 3. kubeadm join en worker1

Token de 15 minutos. El comando completo de join solo pasó por memoria; no quedó en ningún archivo.

```bash
sudo kubeadm token create --print-join-command --ttl 15m           # en cp
sudo kubeadm join k8scp:6443 --token <token> \
    --discovery-token-ca-cert-hash sha256:<hash>                    # en worker1
kubectl wait node/worker1 --for=condition=Ready --timeout=180s      # en cp
kubectl get nodes -o wide
kubectl get nodes -o custom-columns=NODO:.metadata.name,PODCIDR:.spec.podCIDR
```

Salida del join en `worker1`:

```text
[preflight] Running pre-flight checks
[preflight] Reading configuration from the "kubeadm-config" ConfigMap in namespace "kube-system"...
[preflight] Use 'kubeadm init phase upload-config kubeadm --config your-config-file' to re-upload it.
W1219 01:57:43.864809    2922 utils.go:69] The recommended value for "bindAddress" in "KubeProxyConfiguration" is: ::; the provided value is: 0.0.0.0
[kubelet-start] Writing kubelet configuration to file "/var/lib/kubelet/instance-config.yaml"
[patches] Applied patch of type "application/strategic-merge-patch+json" to target "kubeletconfiguration"
[kubelet-start] Writing kubelet configuration to file "/var/lib/kubelet/config.yaml"
[kubelet-start] Writing kubelet environment file with flags to file "/var/lib/kubelet/kubeadm-flags.env"
[kubelet-start] Starting the kubelet
[kubelet-check] Waiting for a healthy kubelet at http://127.0.0.1:10248/healthz. This can take up to 4m0s
[kubelet-check] The kubelet is healthy after 501.697489ms
[kubelet-start] Waiting for the kubelet to perform the TLS Bootstrap

This node has joined the cluster:
* Certificate signing request was sent to apiserver and a response was received.
* The Kubelet was informed of the new secure connection details.

Run 'kubectl get nodes' on the control-plane to see this node join the cluster.

```

La advertencia de `bindAddress` es una recomendación de kubeadm para clústeres con IPv6; este clúster usa solo
IPv4 y no afecta.

Lo que se vio en `cp` (copiado de la pantalla en el momento de la prueba):

```text
rc=0 en 1 s
node/worker1 condition met
NAME      STATUS   ROLES           AGE     VERSION    INTERNAL-IP   EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION      CONTAINER-RUNTIME
cp        Ready    control-plane   2m39s   v1.34.13   10.23.0.10    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
worker1   Ready    <none>          48s     v1.34.13   10.23.0.11    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
NODO      PODCIDR
cp        192.168.0.0/24
worker1   192.168.1.0/24
```

Resultado: el join tarda 1 s y `worker1` queda `Ready` unos 48 s después, con el rango 192.168.1.0/24.
