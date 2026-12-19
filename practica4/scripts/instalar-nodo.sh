#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

# K8S_RAMA indica la rama del repositorio de paquetes de Kubernetes
K8S_RAMA="v1.34"

# K8S_VERSION fija la versión exacta de kubeadm, kubelet y kubectl
K8S_VERSION="1.34.13-1.1"

# CRICTL_VERSION fija la versión del paquete cri-tools
CRICTL_VERSION="1.34.0-1.1"

# CONTAINERD_VERSION fija la versión del paquete containerd.io
CONTAINERD_VERSION="2.3.6-1~ubuntu.24.04~noble"

# ALIAS_CP indica el nombre con el que los nodos encuentran el control plane
ALIAS_CP="k8scp"

# SOCKET_CRI indica el socket CRI de containerd
SOCKET_CRI="unix:///run/containerd/containerd.sock"

# LLAVE_K8S indica dónde se guarda la llave del repositorio de Kubernetes
LLAVE_K8S="/etc/apt/keyrings/kubernetes-apt-keyring.gpg"

# LLAVE_DOCKER indica dónde se guarda la llave del repositorio de containerd.io
LLAVE_DOCKER="/etc/apt/keyrings/docker.asc"

# APT agrupa las opciones de apt-get para esperar el candado y reintentar
APT=(apt-get -o DPkg::Lock::Timeout=600 -o Acquire::Retries=3)

# avisar muestra un mensaje de avance
avisar() {
  printf '==> %s\n' "$*"
}

# fallar muestra el error y detiene la ejecución
fallar() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# mostrar_uso explica cómo se invoca el script
mostrar_uso() {
  printf 'Uso: sudo bash instalar-nodo.sh IP_DEL_CP\n     sudo CP_IP=IP_DEL_CP bash instalar-nodo.sh\n' >&2
}

# dato_sistema obtiene un campo de /etc/os-release
dato_sistema() {
  sed -n "s/^$1=//p" /etc/os-release | tr -d '"'
}

# validar_entorno comprueba permisos, sistema operativo y la IP recibida
validar_entorno() {
  local ip="$1" octeto octetos
  ((EUID == 0)) || fallar "el script necesita ejecutarse con sudo"
  [[ $(dato_sistema ID) == ubuntu && $(dato_sistema VERSION_ID) == 24.04 ]] || fallar "el script está preparado para Ubuntu 24.04"
  if [[ ! $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    mostrar_uso
    fallar "falta la IP del control plane o no es válida"
  fi
  IFS=. read -r -a octetos <<<"$ip"
  for octeto in "${octetos[@]}"; do
    ((10#$octeto <= 255)) || fallar "la IP $ip no es válida"
  done
}

# escribir_si_cambia guarda un contenido solo si es distinto al del archivo
escribir_si_cambia() {
  local destino="$1" contenido="$2"
  if [[ -f $destino && $(<"$destino") == "$contenido" ]]; then
    return 1
  fi
  printf '%s\n' "$contenido" >"$destino"
  chmod 644 "$destino"
}

# desactivar_swap apaga el swap activo y comenta sus líneas en fstab con respaldo
desactivar_swap() {
  swapoff -a
  if grep -Eq '^[^#]+[[:space:]]swap[[:space:]]' /etc/fstab; then
    local respaldo
    respaldo="/etc/fstab.respaldo-$(date +%Y%m%d-%H%M%S)"
    cp -p /etc/fstab "$respaldo"
    sed -E -i 's/^([^#]+[[:space:]]swap[[:space:]].*)$/# \1/' /etc/fstab
    findmnt --verify --tab-file /etc/fstab >/dev/null 2>&1 || {
      cp -p "$respaldo" /etc/fstab
      fallar "fstab quedó inválido, se restauró el respaldo"
    }
    avisar "Swap comentado en fstab, respaldo en $respaldo"
  else
    avisar "fstab no tiene entradas de swap activas"
  fi
}

# configurar_kernel declara los módulos y los parámetros de red y los aplica
configurar_kernel() {
  escribir_si_cambia /etc/modules-load.d/k8s.conf $'overlay\nbr_netfilter' || true
  modprobe overlay
  modprobe br_netfilter
  escribir_si_cambia /etc/sysctl.d/kubernetes.conf \
    $'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1' || true
  sysctl --system >/dev/null
  avisar "Módulos y sysctl aplicados"
}

# configurar_repositorios agrega las llaves y fuentes de Kubernetes y containerd.io
configurar_repositorios() {
  local codigo arquitectura
  if ! command -v curl >/dev/null || ! command -v gpg >/dev/null; then
    "${APT[@]}" update -qq
    "${APT[@]}" install -y -qq ca-certificates curl gpg >/dev/null
  fi
  install -m 0755 -d /etc/apt/keyrings
  if [[ ! -s $LLAVE_K8S ]]; then
    curl -fsSL "https://pkgs.k8s.io/core:/stable:/$K8S_RAMA/deb/Release.key" |
      gpg --dearmor --yes -o "$LLAVE_K8S"
    chmod 644 "$LLAVE_K8S"
  fi
  if [[ ! -s $LLAVE_DOCKER ]]; then
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o "$LLAVE_DOCKER"
    chmod 644 "$LLAVE_DOCKER"
  fi
  codigo="$(dato_sistema VERSION_CODENAME)"
  arquitectura="$(dpkg --print-architecture)"
  escribir_si_cambia /etc/apt/sources.list.d/kubernetes.list \
    "deb [signed-by=$LLAVE_K8S] https://pkgs.k8s.io/core:/stable:/$K8S_RAMA/deb/ /" || true
  escribir_si_cambia /etc/apt/sources.list.d/docker.list \
    "deb [arch=$arquitectura signed-by=$LLAVE_DOCKER] https://download.docker.com/linux/ubuntu $codigo stable" || true
}

# version_instalada indica si un paquete ya está en la versión pedida
version_instalada() {
  [[ $(dpkg-query -W -f='${db:Status-Status} ${Version}' "$1" 2>/dev/null) == "installed $2" ]]
}

# instalar_paquetes instala las versiones fijadas y las retiene
instalar_paquetes() {
  local par pendientes=()
  for par in "containerd.io=$CONTAINERD_VERSION" "cri-tools=$CRICTL_VERSION" \
    "kubeadm=$K8S_VERSION" "kubelet=$K8S_VERSION" "kubectl=$K8S_VERSION"; do
    version_instalada "${par%%=*}" "${par#*=}" || pendientes+=("$par")
  done
  if ((${#pendientes[@]})); then
    avisar "Instalando: ${pendientes[*]}"
    "${APT[@]}" update -qq
    "${APT[@]}" install -y -qq --allow-change-held-packages "${pendientes[@]}" >/dev/null
  else
    avisar "Los paquetes ya están en las versiones fijadas"
  fi
  apt-mark hold kubeadm kubelet kubectl containerd.io >/dev/null
}

# imagen_pause obtiene la imagen pause que espera la versión instalada de kubeadm
imagen_pause() {
  kubeadm config images list --kubernetes-version "v${K8S_VERSION%-*}" 2>/dev/null | grep '/pause:'
}

# configurar_containerd genera la configuración con CRI, cgroups de systemd y pause
configurar_containerd() {
  local pause nueva actual=/etc/containerd/config.toml
  pause="$(imagen_pause)"
  nueva="$(containerd config default |
    sed -E -e 's/(SystemdCgroup[[:space:]]*=[[:space:]]*)false/\1true/' \
      -e "s#^([[:space:]]*sandbox[[:space:]]*=[[:space:]]*).*#\\1'$pause'#")"
  grep -q 'SystemdCgroup = true' <<<"$nueva" || fallar "no se encontró SystemdCgroup en la configuración"
  install -m 0755 -d /etc/containerd
  if [[ -f $actual && $(<"$actual") == "$nueva" ]]; then
    avisar "containerd ya estaba configurado"
    systemctl enable --now containerd >/dev/null 2>&1
  else
    [[ -f $actual ]] && cp -p "$actual" "$actual.respaldo-$(date +%Y%m%d-%H%M%S)"
    printf '%s\n' "$nueva" >"$actual"
    systemctl enable containerd >/dev/null 2>&1
    systemctl restart containerd
    avisar "containerd configurado y reiniciado"
  fi
  containerd config dump | grep 'SystemdCgroup = true' >/dev/null ||
    fallar "containerd no tomó SystemdCgroup = true"
}

# configurar_crictl apunta crictl al socket de containerd
configurar_crictl() {
  escribir_si_cambia /etc/crictl.yaml \
    "runtime-endpoint: $SOCKET_CRI"$'\n'"image-endpoint: $SOCKET_CRI"$'\n'"timeout: 10" || true
}

# agregar_alias deja una sola entrada de k8scp en /etc/hosts
agregar_alias() {
  local ip="$1" nuevo
  nuevo="$(awk -v alias="$ALIAS_CP" '
    /^[[:space:]]*#/ { print; next }
    { for (i = 2; i <= NF; i++) if ($i == alias) next; print }
  ' /etc/hosts)"$'\n'"$ip $ALIAS_CP"
  if escribir_si_cambia /etc/hosts "$nuevo"; then
    avisar "Alias $ALIAS_CP apuntando a $ip"
  else
    avisar "El alias $ALIAS_CP ya estaba"
  fi
}

# habilitar_kubelet activa kubelet, que queda reintentando hasta el init o join
habilitar_kubelet() {
  systemctl enable --now kubelet >/dev/null 2>&1
}

# principal ejecuta la preparación completa del nodo
principal() {
  local ip="${1:-${CP_IP:-}}"
  validar_entorno "$ip"
  desactivar_swap
  configurar_kernel
  configurar_repositorios
  instalar_paquetes
  configurar_containerd
  configurar_crictl
  agregar_alias "$ip"
  habilitar_kubelet
  avisar "Nodo preparado; kubeadm init o join se ejecutan aparte"
}

principal "$@"
