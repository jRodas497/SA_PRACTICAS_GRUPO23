# Inventario de nodos

## Índice

- [Introducción](#introducción)
- [Máquinas virtuales](#máquinas-virtuales)
- [Identidad](#identidad)
- [Red y almacenamiento](#red-y-almacenamiento)
- [Versiones instaladas](#versiones-instaladas)
- [Comprobaciones de conectividad](#comprobaciones-de-conectividad)
- [Conclusiones](#conclusiones)

## Introducción

Aquí dejo anotado lo que quedó creado en la computadora: las dos máquinas, sus direcciones, sus identificadores y las versiones instaladas. Todos los valores salen de las máquinas ya encendidas.

## Máquinas virtuales

| Dato | cp | worker1 |
|---|---|---|
| Rol previsto | control plane | worker |
| Sistema | Ubuntu 24.04.5 LTS | Ubuntu 24.04.5 LTS |
| Kernel | 6.8.0-155-generic | 6.8.0-155-generic |
| vCPU | 2 | 2 |
| Memoria | 4 GB (3.8 GiB visibles) | 2 GB (1.9 GiB visibles) |
| Disco | 20 GB (`cp.qcow2`) | 20 GB (`worker1.qcow2`) |
| IP | `10.77.0.10` | `10.77.0.11` |
| Interfaz | `enp1s0` | `enp1s0` |
| Usuario | `mnl` | `mnl` |
| Inicio automático | sí | sí |

## Identidad

| Dato | cp | worker1 |
|---|---|---|
| Hostname | `cp` | `worker1` |
| MAC | `52:54:00:77:00:10` | `52:54:00:77:00:11` |
| product_uuid | `5856e63c-9ee1-46b1-89ab-66ebe2e8a3e2` | `53bfafce-487d-4c4b-b799-5f6b81753740` |
| machine-id | `5856e63c9ee146b189ab66ebe2e8a3e2` | `53bfafce487d4c4bb7995f6b81753740` |

Los cuatro datos son distintos entre los dos nodos. Noté que el machine-id coincide con el product_uuid de su propia máquina (sin guiones): como la imagen llega sin machine-id, el sistema lo genera en el primer arranque a partir del identificador que le da la máquina virtual.

## Red y almacenamiento

| Elemento | Valor |
|---|---|
| Red de libvirt | `red-k8s` (NAT, puente `virbr-k8s`, inicio automático) |
| Gateway y DNS | `10.77.0.1` |
| Pool de libvirt | `p4-k8s` en `/var/lib/libvirt/images/p4-k8s` |
| Imagen de partida | Ubuntu 24.04 cloud, publicación `release-20261213` |
| SHA256 de la imagen | `ce8aacfc51dca2628edf87901336f21d0443bb9961d8523e727f33d76c2c77e2` |

Cada disco es un qcow2 de 20 GB que parte de la imagen base. Al principio ocupan poco más de 1 GB en el anfitrión y crecen según se usan.

## Versiones instaladas

Las dos máquinas tienen las mismas versiones.

| Componente | Versión | Retenido |
|---|---|---|
| kubeadm | 1.34.13-1.1 | sí |
| kubelet | 1.34.13-1.1 | sí |
| kubectl | 1.34.13-1.1 | sí |
| containerd.io | 2.3.6-1~ubuntu.24.04~noble | sí |
| runc (viene con containerd.io) | 1.5.1 | con containerd.io |
| cri-tools | 1.34.0-1.1 | no |
| kubernetes-cni | 1.7.1-1.1 | no |

## Comprobaciones de conectividad

`scripts/crear-vms.sh` hace estas pruebas al final y se detiene si alguna falla.

| Prueba | Resultado |
|---|---|
| Ping de `cp` a `worker1` y al revés | correcto |
| Resolución DNS de `pkgs.k8s.io` en los dos | correcta |
| Descarga por HTTPS desde los dos (salida a internet) | correcta |
| SSH con llave a los dos desde el anfitrión | correcto |
| Hostname, MAC, product_uuid y machine-id distintos | correcto |

Para repetirlas:

```bash
bash scripts/crear-vms.sh
```

Si las máquinas ya existen, el script no las vuelve a crear; solo las enciende si hace falta y repite las comprobaciones.

## Conclusiones

Las dos máquinas quedaron con los recursos pedidos, en la misma red, con IP fija y sin identificadores repetidos. Crear cada una desde la imagen limpia me evitó tener que corregir identidades después, que es el problema típico al clonar.
