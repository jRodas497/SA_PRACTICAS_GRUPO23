#!/usr/bin/env bash
# Comprueba cada componente del clúster y la forma en que corre (docs/mapa-componentes.md). Solo lee, no cambia nada.
# Se ejecuta en cada nodo con un usuario con sudo: en los dos revisa los servicios de systemd y, donde haya kubectl
# configurado (cp), también los pods estáticos, los DaemonSets y los Deployments.
# Uso: scripts/mapa-componentes.sh [archivo de evidencia]     Códigos de salida: 0 pasa, 1 falla.
set -uo pipefail

# Con un archivo, la salida también queda ahí; si el archivo termina en .md, dentro de un bloque de código Markdown
if [ -n "${1:-}" ]; then
    mkdir -p "$(dirname "$1")"
    case $1 in
        *.md) printf '# Componentes de %s (scripts/mapa-componentes.sh)\n\n```text\n' "$(hostname)" > "$1" ;;
        *) : > "$1" ;;
    esac
    bash "$0" 2>&1 | tee -a "$1"
    codigo=${PIPESTATUS[0]}
    case $1 in *.md) echo '```' >> "$1" ;; esac
    exit "$codigo"
fi

FALLAS=0
esperar() {
    if [ "$2" = "$3" ]; then echo "PASA  $1: $2"; else echo "FALLA $1: obtenido '$2', esperado '$3'"; FALLAS=$((FALLAS + 1)); fi
}

echo "Componentes vistos desde $(hostname), $(date '+%F %T %Z')"
echo
echo "== Servicios de systemd de este nodo"
for servicio in containerd kubelet; do
    esperar "$servicio activo" "$(systemctl is-active "$servicio")" active
    esperar "$servicio arranca con la máquina" "$(systemctl is-enabled "$servicio")" enabled
done
esperar "SystemdCgroup en el archivo de containerd" \
    "$(sudo containerd config dump | awk '$1 == "SystemdCgroup" {print $3}' | sort -u | paste -sd,)" true
# El archivo puede decir una cosa y el proceso en marcha otra, si nadie reinició containerd después de cambiarlo
esperar "SystemdCgroup en el containerd en marcha" \
    "$(sudo crictl info 2>/dev/null | awk -F'[:,]' '/"SystemdCgroup"/ {gsub(/ /, "", $2); print $2}' | sort -u | paste -sd,)" true
echo "Manifiestos de pods estáticos en /etc/kubernetes/manifests:"
sudo find /etc/kubernetes/manifests -name '*.yaml' -printf '  %f\n' 2>/dev/null | sort
esperar "crictl instalado (paquete cri-tools)" "$(command -v crictl >/dev/null && echo si || echo no)" si
echo "Contenedores en containerd:"
command -v crictl >/dev/null && sudo crictl ps

if ! kubectl get --raw /readyz >/dev/null 2>&1; then
    echo
    echo "kubectl no está configurado en este nodo: la parte del clúster se revisa en cp"
else
    echo
    echo "== Nodos"
    kubectl get nodes -o wide
    esperar "Nodos Ready" "$(kubectl get nodes --no-headers | awk '$2 ~ /^Ready/' | wc -l)" \
        "$(kubectl get nodes --no-headers | wc -l)"

    echo
    echo "== Control plane: pods estáticos (Node como dueño y origen file)"
    for componente in etcd kube-apiserver kube-controller-manager kube-scheduler; do
        esperar "$componente" "$(kubectl -n kube-system get pods -l "component=$componente" \
            -o jsonpath='{range .items[*]}{.metadata.ownerReferences[0].kind}/{.metadata.annotations.kubernetes\.io/config\.source}/{.status.containerStatuses[0].ready}{end}')" \
            "Node/file/true"
    done

    echo
    echo "== DaemonSets: un pod por nodo"
    nodos=$(kubectl get nodes --no-headers | wc -l)
    for conjunto in cilium kube-proxy; do
        esperar "$conjunto" "$(kubectl -n kube-system get daemonset "$conjunto" -o jsonpath='{.status.numberReady}')" "$nodos"
    done

    echo
    echo "== Deployments de kube-system"
    for despliegue in coredns cilium-operator; do
        # "listas de deseadas". 0 de 0 no es un estado sano: alguien lo escaló a cero
        replicas=$(kubectl -n kube-system get deployment "$despliegue" \
            -o go-template='{{or .status.readyReplicas 0}} de {{.spec.replicas}}')
        esperado="${replicas##* } de ${replicas##* }"
        if [ "$replicas" = "0 de 0" ]; then esperado="al menos 1 réplica"; fi
        esperar "$despliegue" "$replicas" "$esperado"
    done

    echo
    echo "== Dónde corre cada pod"
    kubectl -n kube-system get pods -o wide
fi

echo
if [ "$FALLAS" -eq 0 ]; then echo "RESULTADO: PASA"; exit 0; fi
echo "RESULTADO: FALLA ($FALLAS comprobaciones)"
exit 1
