# Pods de todo el clúster

Tomada en cp, 2026-12-19 03:35:53 UTC.

```console
$ kubectl get pods -A -o wide
NAMESPACE     NAME                               READY   STATUS    RESTARTS      AGE   IP              NODE      NOMINATED NODE   READINESS GATES
kube-system   cilium-operator-5646c8f9fc-77rxw   1/1     Running   1 (96m ago)   99m   10.23.0.10      cp        <none>           <none>
kube-system   cilium-rbmsx                       1/1     Running   1 (96m ago)   99m   10.23.0.10      cp        <none>           <none>
kube-system   cilium-xjv88                       1/1     Running   3 (89m ago)   98m   10.23.0.11      worker1   <none>           <none>
kube-system   coredns-66bc5c9577-4rqsn           1/1     Running   0             88m   192.168.0.172   cp        <none>           <none>
kube-system   coredns-66bc5c9577-w2n72           1/1     Running   0             89m   192.168.0.207   cp        <none>           <none>
kube-system   etcd-cp                            1/1     Running   1 (96m ago)   99m   10.23.0.10      cp        <none>           <none>
kube-system   kube-apiserver-cp                  1/1     Running   1 (96m ago)   99m   10.23.0.10      cp        <none>           <none>
kube-system   kube-controller-manager-cp         1/1     Running   1 (96m ago)   99m   10.23.0.10      cp        <none>           <none>
kube-system   kube-proxy-g26fc                   1/1     Running   1 (96m ago)   99m   10.23.0.10      cp        <none>           <none>
kube-system   kube-proxy-rgqlk                   1/1     Running   3 (89m ago)   98m   10.23.0.11      worker1   <none>           <none>
kube-system   kube-scheduler-cp                  1/1     Running   3 (87m ago)   92m   10.23.0.10      cp        <none>           <none>
ticketera     ticketera-demo-c98d964c4-5lc76     1/1     Running   0             88m   192.168.1.7     worker1   <none>           <none>
ticketera     ticketera-demo-c98d964c4-tvdhx     1/1     Running   0             88m   192.168.1.142   worker1   <none>           <none>
ticketera     ticketera-demo-c98d964c4-wch9x     1/1     Running   0             88m   192.168.0.138   cp        <none>           <none>
```
