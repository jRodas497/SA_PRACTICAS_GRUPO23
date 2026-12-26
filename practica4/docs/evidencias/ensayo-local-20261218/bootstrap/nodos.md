# Nodos y rango de pods de cada uno

Tomada en cp, 2026-12-19 03:35:53 UTC.

```console
$ kubectl get nodes -o wide
NAME      STATUS   ROLES           AGE    VERSION    INTERNAL-IP   EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION      CONTAINER-RUNTIME
cp        Ready    control-plane   100m   v1.34.13   10.23.0.10    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
worker1   Ready    <none>          98m    v1.34.13   10.23.0.11    <none>        Ubuntu 24.04.5 LTS   6.8.0-155-generic   containerd://2.3.6
```

```console
$ kubectl get nodes -o custom-columns=NODO:.metadata.name,PODCIDR:.spec.podCIDR
NODO      PODCIDR
cp        192.168.0.0/24
worker1   192.168.1.0/24
```
