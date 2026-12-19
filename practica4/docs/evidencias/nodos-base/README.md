# Evidencia de los nodos preparados

## Índice

- [Introducción](#introducción)
- [Archivos](#archivos)
- [Resultados](#resultados)
- [Comprobado después, con el clúster](#comprobado-después-con-el-clúster)
- [Conclusiones](#conclusiones)

## Introducción

Esta carpeta tiene las salidas reales de las dos máquinas después de ejecutar `scripts/instalar-nodo.sh`, antes de inicializar el clúster. Cada archivo muestra el comando que se ejecutó y lo que respondió.

## Archivos

| Archivo | Contenido |
|---|---|
| [anfitrion-vms.txt](anfitrion-vms.txt) | Estado de las máquinas, la red, el pool y los snapshots en libvirt |
| [conectividad-identidades.txt](conectividad-identidades.txt) | Ping, DNS, internet e identidad de cada nodo |
| [cp-antes-reinicio.txt](cp-antes-reinicio.txt) | containerd, swap, módulos, sysctl, paquetes y `/etc/hosts` en `cp` |
| [cp-despues-reinicio.txt](cp-despues-reinicio.txt) | Lo mismo en `cp` después de reiniciar, más las imágenes |
| [worker1-antes-reinicio.txt](worker1-antes-reinicio.txt) | Las mismas comprobaciones en `worker1` |
| [worker1-despues-reinicio.txt](worker1-despues-reinicio.txt) | Lo mismo en `worker1` después de reiniciar |
| [cp-repeticion-script.txt](cp-repeticion-script.txt) | Segunda ejecución del script en `cp` |
| [worker1-repeticion-script.txt](worker1-repeticion-script.txt) | Segunda ejecución del script en `worker1` |
| [worker1-prueba-swap.txt](worker1-prueba-swap.txt) | El script desactivando un swap creado a propósito |
| [cp-preflight.txt](cp-preflight.txt) | `kubeadm init phase preflight` |
| [cp-imagenes-precargadas.txt](cp-imagenes-precargadas.txt) | Imágenes del control plane descargadas de antemano |

## Resultados

| Comprobación | cp | worker1 |
|---|---|---|
| containerd habilitado y activo | sí | sí |
| `SystemdCgroup = true` en la configuración efectiva | sí | sí |
| `swapon --show` sin salida y fstab sin swap | sí | sí |
| Módulos `overlay` y `br_netfilter` cargados | sí | sí |
| Los tres parámetros de sysctl en 1 | sí | sí |
| kubeadm, kubelet, kubectl y containerd.io retenidos | sí | sí |
| Alias `k8scp` en `/etc/hosts` | sí | sí |
| Todo se mantiene después de reiniciar | sí | sí |

El preflight de `cp` terminó con código 0, sin errores ni advertencias, y no creó manifiestos en `/etc/kubernetes/manifests`.

Sobre dos cosas que pueden parecer un problema y no lo son:

- `systemctl is-active kubelet` responde `activating`. Antes de `kubeadm init` o `join` el kubelet no tiene configuración, así que se reinicia solo una y otra vez hasta que la recibe.
- La imagen cloud de Ubuntu no trae swap. Por eso probé aparte, con un archivo temporal, que el script sí lo desactiva y comenta la línea de `fstab`.

## Comprobado después, con el clúster

Las dos cosas que quedaron pendientes ya se comprobaron en el clúster del grupo:

- **Preflight de `kubeadm join` en `worker1`:** no se ejecutó por separado, porque necesita un control plane ya
  inicializado, con su token y el hash de la CA. `kubeadm join` lo corre antes de unir el nodo, y la unión funcionó:
  `worker1` aparece `Ready` con v1.34.13 en
  [despliegue-20261218-002240/01-nodos.txt](../despliegue-20261218-002240/01-nodos.txt).
- **El clúster vuelve a `Ready` después de reiniciar:** se reiniciaron las dos máquinas sin intervención y los dos
  nodos volvieron a `Ready`, con los pods del control plane, Cilium, kube-proxy, CoreDNS y la aplicación
  reiniciados una vez. Ver [despues-reinicio-20261218-002756](../despues-reinicio-20261218-002756/resumen.md) y el
  análisis en [checklist-pruebas.md](../../checklist-pruebas.md#prueba-de-reinicio-lo-que-muestra-la-evidencia).

## Conclusiones

Los dos nodos quedaron preparados de la misma forma y la configuración sobrevivió a un reinicio sin tocar nada. Lo que más me sirvió fue revisar la configuración efectiva (`containerd config dump`) y no solo el archivo, porque es lo que containerd está usando de verdad.
