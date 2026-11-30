#!/bin/bash
# check-hibfix.sh: is the patched kernel still in step with the stock kernel and NVIDIA?
# Read-only. Exit 0 = up to date, 1 = action needed, 2 = hibfix not installed.
set -u

HIB_PKG=linux-cachyos-hibfix
STOCK_PKG=linux-cachyos
NV_HIB=linux-cachyos-hibfix-nvidia-open
NV_UTILS=nvidia-utils

hib_ver=$(pacman -Q "$HIB_PKG" 2>/dev/null | awk '{print $2}')
if [[ -z $hib_ver ]]; then
  echo "hibfix: not installed"
  exit 2
fi

stock_ver=$(pacman -Q "$STOCK_PKG" 2>/dev/null | awk '{print $2}')
nv_ver=$(pacman -Q "$NV_UTILS" 2>/dev/null | awk '{print $2}')
hib_nv=$(pacman -Q "$NV_HIB" 2>/dev/null | awk '{print $2}')
# nvidia-utils version the hibfix module was built against (from its dependency line)
built_for=$(pacman -Qi "$NV_HIB" 2>/dev/null | awk -F': ' '/^Depends On/{print $2}' | tr ' ' '\n' | grep '^nvidia-utils=' | cut -d= -f2)

problems=0
echo "hibfix kernel:       ${hib_ver:-missing}"
echo "stock kernel:        ${stock_ver:-missing}"
echo "hibfix NVIDIA:       ${hib_nv:-missing}"
echo "nvidia-utils:        ${nv_ver:-missing}  (hibfix NVIDIA built for ${built_for:-unknown})"

# The hibfix kernel package should match the stock kernel version it was built from.
if [[ -n $stock_ver && ${hib_ver%-*} != "${stock_ver%-*}" ]]; then
  echo "WARN: stock kernel moved to ${stock_ver%-*}; hibfix is still ${hib_ver%-*}"
  problems=1
fi
if [[ -z $hib_nv ]]; then
  echo "WARN: hibfix NVIDIA module not installed (NVIDIA will not load on hibfix)"
  problems=1
elif [[ -n $nv_ver && -n $built_for && ${nv_ver%-*} != "$built_for" ]]; then
  echo "WARN: nvidia-utils is $nv_ver but hibfix NVIDIA was built for $built_for (display may fail)"
  problems=1
fi

if (( problems )); then
  echo "Action: run ~/Projects/kernel-hibfix/rebuild-hibfix.sh, then approve the install commands it prints."
  exit 1
fi
echo "OK: hibfix matches the stock kernel and NVIDIA driver."
exit 0
