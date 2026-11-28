#!/bin/bash
# Build a bootable boot.img for the SM-T510 (gta3xlwifi).
#
# The Samsung bootloader does not place a separate boot.img ramdisk where the
# kernel expects it. The image that boots therefore embeds kernel Image, DTB
# and initramfs inside uniLoader-t510; uniLoader copies the initramfs to
# CONFIG_RAMDISK_ENTRY (0x84000000) and patches the DTB. The boot.img ramdisk
# section stays empty.
#
# Usage:
#   tools/build-bootimg.sh <rootfs-or-boot-dir> [output.img]
#
# <rootfs-or-boot-dir> is a directory containing the files that
# linux-samsung-gta3xlwifi and postmarketos-mkinitfs install into /boot:
#   vmlinuz                       (generic uniLoader with the kernel Image inside)
#   dtbs/exynos/exynos7904-t510.dtb
#   initramfs                     (XZ, CRC32 - see the mkinitfs patch)
# e.g. ~/.local/var/pmbootstrap/chroot_rootfs_samsung-gta3xlwifi/boot after
# `pmbootstrap install`.
#
# Flash the result from TWRP:
#   adb push boot.img /tmp/boot.img
#   adb shell dd if=/tmp/boot.img of=/dev/block/by-name/boot bs=4M conv=fsync
#
# Requires: git, make, aarch64-linux-gnu-gcc, mkbootimg, python3.
set -euo pipefail

BOOT=${1:?usage: $0 <rootfs-or-boot-dir> [output.img]}
OUT=${2:-boot.img}
[ -d "$BOOT/boot" ] && BOOT="$BOOT/boot"

UNILOADER_REPO=https://github.com/Mollomm1/uniLoader-t510.git
UNILOADER_COMMIT=fa9e10a   # "configs: samsung-gta3xl: enable append linux header by default."
CROSS=${CROSS_COMPILE:-aarch64-linux-gnu-}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo ">> uniLoader-t510 @ $UNILOADER_COMMIT"
git clone -q "$UNILOADER_REPO" "$WORK/uniLoader"
git -C "$WORK/uniLoader" checkout -q "$UNILOADER_COMMIT"

echo ">> extracting kernel Image from $BOOT/vmlinuz"
# The packaged vmlinuz is the generic uniLoader with an empty ramdisk; the
# arm64 Image (magic "ARMd" at offset 56) runs to the end of the file.
python3 - "$BOOT/vmlinuz" "$WORK/uniLoader/blob/Image" <<'EOF'
import sys
d = open(sys.argv[1], 'rb').read()
off = 0
while True:
    i = d.find(b'ARMd', off)
    if i < 0:
        sys.exit("no arm64 Image header found in vmlinuz")
    start = i - 56
    if start >= 0 and start % 4096 == 0:
        break
    off = i + 1
img = d[start:]
open(sys.argv[2], 'wb').write(img)
print(f"   Image at offset {start}, {len(img)} bytes")
EOF

cp "$BOOT/dtbs/exynos/exynos7904-t510.dtb" "$WORK/uniLoader/blob/dtb"
cp "$BOOT/initramfs" "$WORK/uniLoader/blob/ramdisk"
if ! file "$WORK/uniLoader/blob/ramdisk" | grep -q "CRC32"; then
	echo "!! initramfs is not XZ/CRC32 - the kernel cannot unpack it" >&2
	exit 1
fi
echo "   $(strings "$WORK/uniLoader/blob/Image" | grep "Linux version" | head -n1 || true)"

echo ">> building uniLoader"
(
	cd "$WORK/uniLoader"
	make -s ARCH=aarch64 CROSS_COMPILE="$CROSS" gta3xl_defconfig
	make -s ARCH=aarch64 CROSS_COMPILE="$CROSS" arch/aarch64/linker.lds
	make -s ARCH=aarch64 CROSS_COMPILE="$CROSS" -j"$(nproc)"
) >/dev/null

echo ">> mkbootimg"
mkbootimg \
	--kernel "$WORK/uniLoader/uniLoader" \
	--base 0x10000000 --kernel_offset 0 --ramdisk_offset 0 --tags_offset 0 \
	--pagesize 2048 \
	--cmdline "exynos7885.dispaud=1 " \
	-o "$OUT"

size=$(stat -c %s "$OUT")
if [ "$size" -gt $((32 * 1024 * 1024)) ]; then
	echo "!! $OUT is $size bytes, larger than the 32 MiB boot partition" >&2
	exit 1
fi
echo ">> $OUT ($size bytes)"
sha256sum "$OUT"
