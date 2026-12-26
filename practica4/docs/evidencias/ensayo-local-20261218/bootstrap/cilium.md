# Estado de Cilium

Tomada en cp, 2026-12-19 03:35:53 UTC.

```console
$ cilium status
    /¯¯\
 /¯¯\__/¯¯\    Cilium:             OK
 \__/¯¯\__/    Operator:           OK
 /¯¯\__/¯¯\    Envoy DaemonSet:    disabled (using embedded mode)
 \__/¯¯\__/    Hubble Relay:       disabled
    \__/       ClusterMesh:        disabled

DaemonSet              cilium                   Desired: 2, Ready: 2/2, Available: 2/2
Deployment             cilium-operator          Desired: 1, Ready: 1/1, Available: 1/1
Containers:            cilium                   Running: 2
                       cilium-operator          Running: 1
                       clustermesh-apiserver    
                       hubble-relay             
Cluster Pods:          5/5 managed by Cilium
Helm chart version:    1.20.5
Image versions         cilium             quay.io/cilium/cilium:v1.20.5@sha256:<hash>: 2
                       cilium-operator    quay.io/cilium/operator-generic:v1.20.5@sha256:<hash>: 1
```
