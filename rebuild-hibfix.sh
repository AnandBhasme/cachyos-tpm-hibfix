#!/bin/bash
# rebuild-hibfix.sh: rebuild the patched kernel (+ NVIDIA module) from the current CachyOS release.
#
# Steps:
#   1. fetch the upstream kernel recipe and config (CachyOS repo, HTTPS)
#   2. write our PKGBUILD: separate package name, TPM event-log fix with a guard
#   3. download the NVIDIA source and patches, compute and pin their b2sums
#      (checksums are computed from the official downloads; --skipchecksums is never used)
#   4. build with the NVIDIA module enabled
#   5. print the install commands; nothing is installed by this script
#
# Usage: rebuild-hibfix.sh          (build only)
set -euo pipefail

WORK="$HOME/Projects/kernel-hibfix"
UP="$WORK/upstream"
NVDL="$WORK/nvidia-dl"
LOG="$WORK/rebuild-$(date +%F-%H%M).log"
CACHY_RAW="https://raw.githubusercontent.com/CachyOS/linux-cachyos/master/linux-cachyos"
PATCH_RAW="https://raw.githubusercontent.com/cachyos/kernel-patches/master"

mkdir -p "$UP" "$NVDL"

# GitHub downloads. One of raw.githubusercontent.com's addresses (185.199.109.133) fails
# the TLS handshake on this network, so after a failed try the other CDN addresses are
# tried by name (--resolve); the certificate is still checked against the hostname.
gh_fetch() {  # gh_fetch OUTFILE URL
  curl -fL --retry 2 --retry-all-errors --retry-delay 2 -o "$1" "$2" && return 0
  local ip
  for ip in 185.199.108.133 185.199.110.133 185.199.111.133; do
    curl -fL --retry 2 --retry-all-errors --retry-delay 2 \
      --resolve "raw.githubusercontent.com:443:$ip" -o "$1" "$2" && return 0
  done
  echo "download failed from every address: $2" >&2
  return 1
}
exec > >(tee -a "$LOG") 2>&1
echo "== rebuild-hibfix $(date -Iseconds)"

# 1. upstream recipe and config
gh_fetch "$UP/PKGBUILD" "$CACHY_RAW/PKGBUILD"
gh_fetch "$UP/config" "$CACHY_RAW/config"

# version facts from the recipe
kver=$(sed -nE 's/^_major=(.*)/\1/p' "$UP/PKGBUILD" | head -1)
kminor=$(sed -nE 's/^_minor=(.*)/\1/p' "$UP/PKGBUILD" | head -1)
nvver=$(sed -nE 's/^_nv_ver=(.*)/\1/p' "$UP/PKGBUILD" | head -1)
echo "kernel ${kver}.${kminor}, NVIDIA open module ${nvver}"

# The NVIDIA module must match the installed driver, or the display fails.
installed_nv=$(pacman -Q nvidia-utils 2>/dev/null | awk '{print $2}' | cut -d- -f1)
if [[ -n $installed_nv && $installed_nv != "$nvver" ]]; then
  echo "STOP: recipe NVIDIA is $nvver but installed nvidia-utils is $installed_nv."
  echo "      Wait for CachyOS to ship a recipe matching your driver, then rerun."
  exit 1
fi

# 2. our PKGBUILD: separate name, TPM fix with guard, NVIDIA on
python3 -I - "$UP/PKGBUILD" "$WORK/PKGBUILD" <<'PY'
import sys
src = open(sys.argv[1]).read()
a = "else\n    _pkgsuffix=cachyos\nfi"
assert src.count(a) == 1, "package suffix block changed upstream; review manually"
src = src.replace(a, "else\n    _pkgsuffix=cachyos-hibfix\nfi")
b = '    cd "$_srcname"\n'
i = src.index('prepare() {')
j = src.index(b, i)
hook = b + '''
    # TPM event-log hibernate fix: allocate the log as loader data, not ACPI reclaim.
    grep -q 'efi_bs_call(allocate_pool, EFI_ACPI_RECLAIM_MEMORY,' drivers/firmware/efi/libstub/tpm.c \\
      || { echo "tpm.c allocation line not found; not building" >&2; return 1; }
    sed -i 's/efi_bs_call(allocate_pool, EFI_ACPI_RECLAIM_MEMORY,/efi_bs_call(allocate_pool, EFI_LOADER_DATA,/' drivers/firmware/efi/libstub/tpm.c
    grep -q 'EFI_LOADER_DATA,' drivers/firmware/efi/libstub/tpm.c || { echo "tpm.c patch did not apply" >&2; return 1; }
'''
src = src[:j] + hook + src[j + len(b):]
open(sys.argv[2], 'w').write(src)
print("PKGBUILD written")
PY
cp "$UP/config" "$WORK/config"

# 3. NVIDIA source and patches: download, then compute and pin b2sums
P="$PATCH_RAW/${kver}/misc/nvidia"
nv_tar="NVIDIA-kernel-module-source-${nvver}.tar.xz"
curl -fL --retry 5 --retry-all-errors -o "$NVDL/$nv_tar" \
  "https://download.nvidia.com/XFree86/NVIDIA-kernel-module-source/$nv_tar"
patches=(
  "0001-fix-dsc-correct-RC-parameter-tables-to-match-VESA-DS.patch"
  "0002-fix-dp-add-Bigscreen-Beyond-VR-headset-to-WAR-databa.patch"
  "0004-Open-sysfs-config-from-the-userspace-root-on-${kver}.patch"
)
for p in "${patches[@]}"; do
  gh_fetch "$NVDL/$p" "$P/$p"
done
# Sanity: each download must be non-trivial; a tiny file is an error page.
for f in "$NVDL/$nv_tar" "${patches[@]/#/$NVDL/}"; do
  [[ $(stat -c %s "$f") -gt 500 ]] || { echo "download looks wrong: $f"; exit 1; }
done

new_sums=()
for f in "$nv_tar" "${patches[@]}"; do
  new_sums+=("$(b2sum "$NVDL/$f" | cut -d' ' -f1)")
done

python3 -I - "$WORK/PKGBUILD" "${new_sums[@]}" <<'PY'
import re, sys
path, sums = sys.argv[1], sys.argv[2:]
src = open(path).read()
m = re.search(r"^b2sums=\((.*?)\)\n", src, re.S | re.M)
assert m, "b2sums array not found"
entries = re.findall(r"'([^']*)'", m.group(1))
# Order when NVIDIA is on: tarball, asc, config, dkms-clang, then NVIDIA entries.
assert len(entries) >= 4, "unexpected checksum layout"
entries = entries[:4] + sums + entries[4:]
body = "b2sums=(" + "\n        ".join("'%s'" % e for e in entries) + ")\n"
src = src[:m.start()] + body + src[m.end():]
open(path, "w").write(src)
print("pinned %d NVIDIA checksums" % len(sums))
PY

# 4. build (no --skipchecksums: every source is verified)
cd "$WORK"
echo "building (about an hour)..."
_build_nvidia_open=yes makepkg --config "$WORK/makepkg-hibfix.conf" -f --noconfirm

# 5. report and print the commands; nothing is installed here
# Only this build's version: older built packages stay in the folder and must not be installed.
pkgs=$(ls -1 "$WORK"/linux-cachyos-hibfix*-"${kver}.${kminor}"-*-x86_64.pkg.tar.zst 2>/dev/null || true)
echo "== built packages:"; echo "$pkgs"
cat <<EOF

== To install (run in Konsole, after reviewing the log: $LOG)
sudo pacman -U $(echo $pkgs | tr '\n' ' ')
sudo cp /usr/lib/modules/${kver}.${kminor}-1-cachyos-hibfix/vmlinuz /boot/vmlinuz-linux-cachyos-hibfix
sudo mkinitcpio -p linux-cachyos-hibfix
$WORK/check-hibfix.sh
EOF
