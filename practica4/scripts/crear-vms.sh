#!/usr/bin/env bash
set -euo pipefail
umask 077
export LC_ALL=C

# DIR_P4 indica la carpeta de la práctica, calculada desde la ubicación del script
DIR_P4="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# VM_USUARIO indica el usuario administrador que se crea en los nodos
VM_USUARIO="${VM_USUARIO:-mnl}"

# HASH_ARCHIVO indica el archivo local con el hash de la contraseña de consola
HASH_ARCHIVO="${HASH_ARCHIVO:-$HOME/.p4_vm_hash}"

# LLAVE_PRIVADA indica la llave SSH con la que se entra a los nodos
LLAVE_PRIVADA="${LLAVE_PRIVADA:-$HOME/.ssh/p4_vm}"

# LLAVE_PUBLICA indica la llave SSH que se autoriza en los nodos
LLAVE_PUBLICA="${LLAVE_PUBLICA:-$LLAVE_PRIVADA.pub}"

# RED indica el nombre de la red NAT, igual al del archivo XML
RED="red-k8s"

# RED_CIDR indica el rango de la red de los nodos
RED_CIDR="10.77.0.0/24"

# ZONA_HORARIA indica la zona de los nodos, por defecto la misma del anfitrión
ZONA_HORARIA="${ZONA_HORARIA:-$(timedatectl show -p Timezone --value 2>/dev/null || echo Etc/UTC)}"

# GATEWAY indica la puerta de enlace y el DNS de los nodos
GATEWAY="10.77.0.1"

# NODOS lista cada nodo como nombre, IP, MAC, memoria en MiB y vCPU
NODOS=(
  "cp 10.77.0.10 52:54:00:77:00:10 4096 2"
  "worker1 10.77.0.11 52:54:00:77:00:11 2048 2"
)

# DISCO_TAMANO indica la capacidad del disco de cada nodo
DISCO_TAMANO="20G"

# POOL indica el nombre del pool de almacenamiento de libvirt
POOL="p4-k8s"

# POOL_RUTA indica la carpeta donde libvirt guarda los volúmenes del pool
POOL_RUTA="/var/lib/libvirt/images/p4-k8s"

# IMAGEN_SERIE fija la publicación de la imagen de Ubuntu 24.04
IMAGEN_SERIE="20261213"

# IMAGEN_URL indica la carpeta oficial de la publicación elegida
IMAGEN_URL="https://cloud-images.ubuntu.com/releases/noble/release-$IMAGEN_SERIE"

# IMAGEN_ARCHIVO indica el nombre de la imagen dentro de la publicación
IMAGEN_ARCHIVO="ubuntu-24.04-server-cloudimg-amd64.img"

# VOLUMEN_BASE indica el volumen de solo lectura del que parten los discos
VOLUMEN_BASE="noble-$IMAGEN_SERIE.qcow2"

# DIR_CACHE indica la carpeta local donde se conserva la imagen descargada
DIR_CACHE="${DIR_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/p4-vms}"

# LLAVERO indica las llaves de Ubuntu para validar la firma de las sumas
LLAVERO="/usr/share/keyrings/ubuntu-cloudimage-keyring.gpg"

# DIR_TMP indica la carpeta temporal privada para los datos sensibles
DIR_TMP="$(mktemp -d)"
trap 'rm -rf "$DIR_TMP"' EXIT

# avisar muestra un mensaje de avance
avisar() {
  printf '==> %s\n' "$*"
}

# fallar muestra el error y detiene la ejecución
fallar() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# v ejecuta virsh sobre el libvirt del sistema
v() {
  virsh -c qemu:///system "$@"
}

# en_lista comprueba que un nombre aparezca en la salida de un listado de virsh
en_lista() {
  local nombre="$1"
  shift
  v "$@" | grep -x -- "$nombre" >/dev/null
}

# conectar abre una sesión SSH en el nodo indicado por su IP
conectar() {
  local ip="$1"
  shift
  ssh -i "$LLAVE_PRIVADA" -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
    -o ConnectTimeout=5 "$VM_USUARIO@$ip" "$@"
}

# comprobar_requisitos valida herramientas, KVM, permisos y archivos necesarios
comprobar_requisitos() {
  local orden
  for orden in virsh virt-install cloud-localds curl sha256sum ssh ip; do
    command -v "$orden" >/dev/null || fallar "falta la herramienta $orden"
  done
  [[ -e /dev/kvm ]] || fallar "no existe /dev/kvm, falta la virtualización KVM"
  v list --all >/dev/null || fallar "sin acceso a libvirt, el usuario debe pertenecer al grupo libvirt"
  [[ -r $HASH_ARCHIVO ]] || fallar "no se puede leer $HASH_ARCHIVO"
  [[ -r $LLAVE_PUBLICA ]] || fallar "no se puede leer $LLAVE_PUBLICA"
  grep -Eq '^[$](y|6|5|2[aby])[$]' "$HASH_ARCHIVO" || fallar "el hash de la contraseña no tiene un formato válido"
}

# preparar_red define la red NAT, la inicia y le activa el inicio automático
preparar_red() {
  if ! en_lista "$RED" net-list --all --name; then
    if [[ -n $(ip -4 route show to root "$RED_CIDR") ]] ||
      ip -4 route show to match "$RED_CIDR" | grep -v '^default' >/dev/null; then
      fallar "el rango $RED_CIDR se solapa con una ruta existente"
    fi
    avisar "Definiendo la red $RED"
    v net-define "$DIR_P4/vm/red-k8s.xml" >/dev/null
  fi
  en_lista "$RED" net-list --name || v net-start "$RED" >/dev/null
  v net-autostart "$RED" >/dev/null
}

# preparar_pool define el pool de volúmenes, lo inicia y le activa el inicio automático
preparar_pool() {
  if ! en_lista "$POOL" pool-list --all --name; then
    avisar "Definiendo el pool $POOL"
    v pool-define-as "$POOL" dir --target "$POOL_RUTA" >/dev/null
    v pool-build "$POOL" >/dev/null
  fi
  en_lista "$POOL" pool-list --name || v pool-start "$POOL" >/dev/null
  v pool-autostart "$POOL" >/dev/null
  v pool-refresh "$POOL" >/dev/null
}

# descargar_imagen baja la imagen oficial y verifica su suma SHA256
descargar_imagen() {
  local imagen="$DIR_CACHE/$IMAGEN_SERIE/$IMAGEN_ARCHIVO"
  mkdir -p "$DIR_CACHE/$IMAGEN_SERIE"
  curl -fsSL "$IMAGEN_URL/SHA256SUMS" -o "$DIR_TMP/SHA256SUMS"
  if [[ -r $LLAVERO ]] && command -v gpgv >/dev/null; then
    curl -fsSL "$IMAGEN_URL/SHA256SUMS.gpg" -o "$DIR_TMP/SHA256SUMS.gpg"
    gpgv --keyring "$LLAVERO" "$DIR_TMP/SHA256SUMS.gpg" "$DIR_TMP/SHA256SUMS" 2>/dev/null ||
      fallar "la firma de SHA256SUMS no es válida"
    avisar "Firma de SHA256SUMS correcta"
  fi
  if [[ ! -f $imagen ]]; then
    avisar "Descargando la imagen $IMAGEN_SERIE"
    curl -fL --retry 3 -o "$imagen.parcial" "$IMAGEN_URL/$IMAGEN_ARCHIVO"
    mv "$imagen.parcial" "$imagen"
  fi
  grep -E " \*?$IMAGEN_ARCHIVO\$" "$DIR_TMP/SHA256SUMS" >"$DIR_TMP/suma"
  (cd "$DIR_CACHE/$IMAGEN_SERIE" && sha256sum -c "$DIR_TMP/suma") ||
    fallar "la suma SHA256 no coincide, borrar $imagen y repetir"
}

# subir_imagen_base copia la imagen verificada a un volumen del pool
subir_imagen_base() {
  local imagen="$DIR_CACHE/$IMAGEN_SERIE/$IMAGEN_ARCHIVO"
  if en_volumen "$VOLUMEN_BASE"; then
    return 0
  fi
  descargar_imagen
  avisar "Subiendo la imagen al pool $POOL"
  v vol-create-as "$POOL" "$VOLUMEN_BASE" "$(stat -c %s "$imagen")" --format qcow2 >/dev/null
  if ! v vol-upload --pool "$POOL" "$VOLUMEN_BASE" "$imagen" >/dev/null; then
    v vol-delete --pool "$POOL" "$VOLUMEN_BASE" >/dev/null
    fallar "no se pudo subir la imagen"
  fi
  v pool-refresh "$POOL" >/dev/null
}

# en_volumen comprueba que un volumen exista en el pool
en_volumen() {
  v vol-info --pool "$POOL" "$1" >/dev/null 2>&1
}

# rellenar_plantilla sustituye los marcadores de una plantilla de cloud-init
rellenar_plantilla() {
  local plantilla="$1" destino="$2" nombre="$3" ip="$4" mac="$5"
  local texto hash llave
  texto="$(<"$plantilla")"
  hash="$(<"$HASH_ARCHIVO")"
  llave="$(<"$LLAVE_PUBLICA")"
  texto="${texto//@HOSTNAME@/"$nombre"}"
  texto="${texto//@USUARIO@/"$VM_USUARIO"}"
  texto="${texto//@HASH@/"$hash"}"
  texto="${texto//@LLAVE@/"$llave"}"
  texto="${texto//@IP@/"$ip"}"
  texto="${texto//@MAC@/"$mac"}"
  texto="${texto//@GATEWAY@/"$GATEWAY"}"
  texto="${texto//@ZONA@/"$ZONA_HORARIA"}"
  printf '%s\n' "$texto" >"$destino"
}

# crear_semilla genera el disco de cloud-init de un nodo y lo sube al pool
crear_semilla() {
  local nombre="$1" ip="$2" mac="$3"
  local dir="$DIR_TMP/$nombre" volumen="$1-seed.iso" archivo
  mkdir -p "$dir"
  for archivo in user-data meta-data network-config; do
    rellenar_plantilla "$DIR_P4/vm/cloud-init/$archivo.yaml" "$dir/$archivo" "$nombre" "$ip" "$mac"
  done
  cloud-localds -N "$dir/network-config" "$dir/seed.iso" "$dir/user-data" "$dir/meta-data"
  if en_volumen "$volumen"; then
    v vol-delete --pool "$POOL" "$volumen" >/dev/null
  fi
  v vol-create-as "$POOL" "$volumen" "$(stat -c %s "$dir/seed.iso")" --format raw >/dev/null
  v vol-upload --pool "$POOL" "$volumen" "$dir/seed.iso" >/dev/null
}

# crear_nodo crea el disco y la máquina virtual de un nodo si todavía no existen
crear_nodo() {
  local nombre="$1" ip="$2" mac="$3" memoria="$4" vcpus="$5"
  if en_lista "$nombre" list --all --name; then
    v domblklist "$nombre" | grep -F "$POOL_RUTA/$nombre.qcow2" >/dev/null ||
      fallar "ya existe una máquina llamada $nombre que no creó este script"
    avisar "La máquina $nombre ya existe"
  else
    if ! en_volumen "$nombre.qcow2"; then
      v vol-create-as "$POOL" "$nombre.qcow2" "$DISCO_TAMANO" --format qcow2 \
        --backing-vol "$VOLUMEN_BASE" --backing-vol-format qcow2 >/dev/null
    fi
    crear_semilla "$nombre" "$ip" "$mac"
    avisar "Creando la máquina $nombre"
    virt-install --connect qemu:///system --name "$nombre" \
      --memory "$memoria" --vcpus "$vcpus" --cpu host-passthrough \
      --osinfo ubuntu24.04 --import \
      --disk "vol=$POOL/$nombre.qcow2,bus=virtio" \
      --disk "vol=$POOL/$nombre-seed.iso,device=cdrom" \
      --network "network=$RED,mac=$mac,model=virtio" \
      --graphics none --console pty,target_type=serial --noautoconsole
  fi
  v autostart "$nombre" >/dev/null
  en_lista "$nombre" list --name || v start "$nombre" >/dev/null
}

# esperar_nodo aguarda a que el nodo acepte SSH y termine cloud-init
esperar_nodo() {
  local nombre="$1" ip="$2" intento estado=0
  avisar "Esperando a $nombre ($ip)"
  for ((intento = 1; intento <= 60; intento++)); do
    conectar "$ip" true 2>/dev/null && break
    ((intento == 60)) && fallar "$nombre no respondió por SSH"
    sleep 5
  done
  conectar "$ip" 'cloud-init status --wait' || estado=$?
  ((estado == 0 || estado == 2)) || fallar "cloud-init falló en $nombre"
}

# verificar_red prueba el ping entre nodos, el DNS y la salida a internet
verificar_red() {
  local nodo otro nombre ip otro_nombre otra_ip
  for nodo in "${NODOS[@]}"; do
    read -r nombre ip _ <<<"$nodo"
    for otro in "${NODOS[@]}"; do
      read -r otro_nombre otra_ip _ <<<"$otro"
      [[ $nombre == "$otro_nombre" ]] && continue
      conectar "$ip" "ping -c 2 -W 3 $otra_ip >/dev/null" || fallar "$nombre no llega a $otro_nombre"
      avisar "$nombre -> $otro_nombre: ping correcto"
    done
    conectar "$ip" 'getent ahostsv4 pkgs.k8s.io >/dev/null' || fallar "$nombre no resuelve nombres"
    conectar "$ip" 'curl -fsS -m 20 -o /dev/null https://pkgs.k8s.io/core:/stable:/v1.34/deb/Release' ||
      fallar "$nombre no tiene salida a internet"
    avisar "$nombre: DNS y salida a internet correctos"
  done
}

# verificar_identidades muestra y compara los datos que deben ser distintos
verificar_identidades() {
  local nodo nombre ip
  : >"$DIR_TMP/identidades"
  for nodo in "${NODOS[@]}"; do
    read -r nombre ip _ <<<"$nodo"
    conectar "$ip" bash -s >>"$DIR_TMP/identidades" <<'REMOTO'
tarjeta="$(ip -4 route show default | awk '{ print $5; exit }')"
printf '%s %s %s %s\n' "$(hostnamectl --static)" "$(cat "/sys/class/net/$tarjeta/address")" \
  "$(sudo cat /sys/class/dmi/id/product_uuid)" "$(cat /etc/machine-id)"
REMOTO
  done
  awk '{ printf "    hostname=%s mac=%s product_uuid=%s machine-id=%s\n", $1, $2, $3, $4 }' "$DIR_TMP/identidades"
  local columna
  for columna in 1 2 3 4; do
    [[ -z $(cut -d' ' -f"$columna" "$DIR_TMP/identidades" | sort | uniq -d) ]] ||
      fallar "hay identidades repetidas entre los nodos"
  done
  avisar "Las identidades de los nodos son distintas"
}

# principal ejecuta la creación completa y las comprobaciones finales
principal() {
  local nodo nombre ip mac memoria vcpus
  comprobar_requisitos
  preparar_red
  preparar_pool
  subir_imagen_base
  for nodo in "${NODOS[@]}"; do
    read -r nombre ip mac memoria vcpus <<<"$nodo"
    crear_nodo "$nombre" "$ip" "$mac" "$memoria" "$vcpus"
  done
  for nodo in "${NODOS[@]}"; do
    read -r nombre ip _ <<<"$nodo"
    esperar_nodo "$nombre" "$ip"
  done
  verificar_red
  verificar_identidades
}

principal "$@"
