# DNS desde un pod

Tomada en cp, 2026-12-19 03:35:54 UTC.

```console
$ kubectl run evidencia-dns-11015 --image=busybox:1.37 --restart=Never --command -- sleep 600
pod/evidencia-dns-11015 created
```

```console
$ kubectl wait pod/evidencia-dns-11015 --for=condition=Ready --timeout=90s
pod/evidencia-dns-11015 condition met
```

```console
$ kubectl get pod evidencia-dns-11015 -o wide
NAME                  READY   STATUS    RESTARTS   AGE   IP              NODE      NOMINATED NODE   READINESS GATES
evidencia-dns-11015   1/1     Running   0          2s    192.168.1.107   worker1   <none>           <none>
```

```console
$ kubectl exec evidencia-dns-11015 -- nslookup kubernetes.default.svc.cluster.local
Server:		10.96.0.10
Address:	10.96.0.10:53


Name:	kubernetes.default.svc.cluster.local
Address: 10.96.0.1

```
