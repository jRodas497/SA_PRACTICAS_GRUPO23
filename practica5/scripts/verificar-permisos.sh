#!/usr/bin/env bash
# Comprueba los permisos de las tres identidades de Jenkins (T08): lo que deben poder hacer y lo que no.
# Uso: scripts/verificar-permisos.sh
# Sale con 0 si todo coincide con lo esperado y con 1 si algún permiso sobra o falta.
# Usa kubectl auth can-i --as (suplantación), así que necesita el kubeconfig de administrador del clúster.
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib/comun.sh
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl
exigir_contexto

fallas=0

# revisar ESPERADO CUENTA VERBO RECURSO [NAMESPACE]
revisar() {
    local esperado=$1 cuenta=$2 verbo=$3 recurso=$4 ns=${5:-} obtenido donde
    local args=(auth can-i "$verbo" "$recurso" --as="system:serviceaccount:jenkins:$cuenta")
    if [ -n "$ns" ]; then
        args+=(-n "$ns")
        donde=$ns
    else
        donde="(clúster)"
    fi
    obtenido=$(kubectl "${args[@]}" 2>/dev/null || true)
    obtenido=${obtenido%%[[:space:]]*}
    if [ "$obtenido" = "$esperado" ]; then
        printf 'PASA   %-19s %-3s %-7s %-34s %s\n' "$cuenta" "$esperado" "$verbo" "$recurso" "$donde"
    else
        printf 'FALLA  %-19s %-3s %-7s %-34s %s (respondió %s)\n' "$cuenta" "$esperado" "$verbo" "$recurso" "$donde" "${obtenido:-nada}"
        fallas=$((fallas + 1))
    fi
}

echo "jenkins-despliegue: Helm solo en staging y produccion"
for ns in staging produccion; do
    revisar yes jenkins-despliegue create deployments.apps "$ns"
    revisar yes jenkins-despliegue patch deployments.apps "$ns"
    revisar yes jenkins-despliegue delete services "$ns"
    revisar yes jenkins-despliegue create configmaps "$ns"
    revisar yes jenkins-despliegue create secrets "$ns"
    revisar yes jenkins-despliegue create poddisruptionbudgets.policy "$ns"
    revisar yes jenkins-despliegue watch replicasets.apps "$ns"
    revisar yes jenkins-despliegue list pods "$ns"
    revisar yes jenkins-despliegue get pods/log "$ns"
    revisar no jenkins-despliegue create pods "$ns"
    revisar no jenkins-despliegue create pods/exec "$ns"
    revisar no jenkins-despliegue create pods/portforward "$ns"
    revisar no jenkins-despliegue delete persistentvolumeclaims "$ns"
    revisar no jenkins-despliegue create rolebindings.rbac.authorization.k8s.io "$ns"
done
for ns in default jenkins kube-system; do
    revisar no jenkins-despliegue create deployments.apps "$ns"
    revisar no jenkins-despliegue get secrets "$ns"
done
revisar no jenkins-despliegue create namespaces
revisar no jenkins-despliegue list nodes
revisar no jenkins-despliegue create clusterrolebindings.rbac.authorization.k8s.io

echo "jenkins (controller): pods agente solo en jenkins"
revisar yes jenkins create pods jenkins
revisar yes jenkins delete pods jenkins
revisar yes jenkins get pods/log jenkins
revisar yes jenkins create pods/exec jenkins
revisar yes jenkins watch configmaps jenkins
revisar no jenkins get secrets jenkins
revisar no jenkins create pods staging
revisar no jenkins create pods produccion
revisar no jenkins create deployments.apps produccion
revisar no jenkins list nodes

echo "jenkins-agente: sin permisos"
revisar no jenkins-agente get pods jenkins
revisar no jenkins-agente get secrets jenkins
revisar no jenkins-agente list deployments.apps staging

if [ "$fallas" -gt 0 ]; then
    echo "$fallas permisos no son los esperados"
    exit 1
fi
echo "Todos los permisos son los esperados"
