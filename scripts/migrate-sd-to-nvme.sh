#!/usr/bin/env bash
# ==============================================================================
# scripts/migrate-sd-to-nvme.sh
# Copia o sistema em execução no microSD para um SSD NVMe (Raspberry Pi OS).
# O microSD é apenas lido. TUDO o que houver no NVMe é apagado.
#
# Uso (dentro do Pi):
#   sudo bash migrate-sd-to-nvme.sh            # exige NVMe vazio
#   sudo bash migrate-sd-to-nvme.sh --refazer  # refaz uma migração interrompida
# ==============================================================================
set -euo pipefail

SRC=/dev/mmcblk0
DST=/dev/nvme0n1
REDO="${1:-}"

die() { echo "[ERRO] $1" >&2; exit 1; }
step() { echo; echo "▶ $1"; }

[[ $EUID -eq 0 ]] || die "Execute com sudo."
[[ -z "$REDO" || "$REDO" == "--refazer" ]] || die "Opção desconhecida: $REDO"
[[ "$(findmnt -no SOURCE /)" == "${SRC}p2" ]] || die "O sistema não está rodando em ${SRC}p2."
[[ "$(findmnt -no SOURCE /boot/firmware)" == "${SRC}p1" ]] || die "/boot/firmware não está em ${SRC}p1."
[[ -b "$DST" ]] || die "$DST não encontrado."
for cmd in sfdisk wipefs mkfs.vfat mkfs.ext4 rsync partprobe udevadm blkid fsck.ext4; do
  command -v "$cmd" >/dev/null || die "Comando ausente: $cmd"
done
if lsblk -nro MOUNTPOINTS "$DST" | grep -q '[^[:space:]]'; then
  die "$DST tem partições montadas."
fi
if [[ -n "$(wipefs -n "$DST")" && "$REDO" != "--refazer" ]]; then
  die "$DST não está vazio. Confira o disco; para apagá-lo e recomeçar, use --refazer."
fi
USED=$(df -B1 --output=used / | tail -1)
SIZE=$(blockdev --getsize64 "$DST")
(( SIZE > USED + 4 * 1024 * 1024 * 1024 )) || die "$DST é pequeno demais."

lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS "$SRC" "$DST"
echo
echo "TODO o conteúdo de $DST será APAGADO. O microSD não será alterado."
read -r -p "Digite APAGAR para continuar: " answer
[[ "$answer" == "APAGAR" ]] || die "Cancelado. Nada foi alterado."

step "1/5 Particionando o NVMe"
wipefs -aq "$DST"
sfdisk -q "$DST" <<'PARTS'
label: dos
start=16384, size=1048576, type=c
start=1064960, type=83
PARTS
partprobe "$DST"
udevadm settle

step "2/5 Formatando"
mkfs.vfat -F 32 -n bootfs "${DST}p1" >/dev/null
mkfs.ext4 -q -F -L rootfs "${DST}p2"
udevadm settle

MNT=$(mktemp -d /run/nvme-migration.XXXXXX)
cleanup() {
  if mountpoint -q "$MNT/boot/firmware"; then umount "$MNT/boot/firmware"; fi
  if mountpoint -q "$MNT"; then umount "$MNT"; fi
  rmdir "$MNT" 2>/dev/null || true
}
trap cleanup EXIT
mount "${DST}p2" "$MNT"

step "3/5 Copiando o sistema (alguns minutos)"
# -x não atravessa outros sistemas de arquivos; /var/swap é recriado no boot.
# O código 24 (arquivo sumiu durante a cópia) é normal num sistema em uso.
rc=0
rsync -aHAXx --numeric-ids --info=progress2 --exclude=/var/swap / "$MNT/" || rc=$?
(( rc == 0 || rc == 24 )) || die "rsync falhou (código $rc)."
mkdir -p "$MNT/boot/firmware"
mount "${DST}p1" "$MNT/boot/firmware"
rsync -rt /boot/firmware/ "$MNT/boot/firmware/"

step "4/5 Apontando o boot para o NVMe"
for n in 1 2; do
  old=$(blkid -s PARTUUID -o value "${SRC}p$n")
  new=$(blkid -p -s PART_ENTRY_UUID -o value "${DST}p$n")
  [[ -n "$old" && -n "$new" && "$old" != "$new" ]] || die "PARTUUID inválido na partição $n."
  sed -i "s/PARTUUID=$old/PARTUUID=$new/g" "$MNT/etc/fstab" "$MNT/boot/firmware/cmdline.txt"
  grep -q "PARTUUID=$new" "$MNT/etc/fstab" || die "fstab não foi atualizado."
done
grep -q "root=PARTUUID=$new" "$MNT/boot/firmware/cmdline.txt" || die "cmdline.txt não foi atualizado."

step "5/5 Gravando e verificando"
sync
cleanup
trap - EXIT
fsck.ext4 -fn "${DST}p2"

echo
echo "✅ Migração concluída. Reinicie com: sudo reboot"
echo "   Depois confira: findmnt /   (deve mostrar ${DST}p2)"
