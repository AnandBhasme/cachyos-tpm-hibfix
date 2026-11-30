# cachyos-tpm-hibfix

Automated build and maintenance scripts for a patched CachyOS Linux kernel that resolves hibernation failure caused by UEFI firmware and TPM event log memory mapping inconsistencies.

---

## Background and Firmware Analysis

### The Problem
On certain UEFI platforms (notably ASUS TUF / ROG laptops and AMD Framework systems), restoring from hibernation fails consistently:
- Running `systemctl hibernate` successfully writes the memory image to swap and powers off.
- Upon booting to resume, the kernel detects an inconsistent physical memory map (`Image mismatch: architecture specific data` or `Error -1`).
- The kernel aborts the resume sequence to prevent memory corruption and falls back to a clean cold boot, losing the session.

### Firmware Analysis
When the Linux kernel prepares to hibernate, it records the physical memory layout (EFI / E820 memory map). During resume, the early boot stub checks the current EFI memory map against the stored map.

Analyzing firmware behavior on the ASUS TUF Gaming A15 (FA506IC) revealed that:
1. The UEFI firmware and integrated AMD fTPM (Firmware TPM) do not produce a strictly deterministic memory layout across cold boots and resume cycles.
2. An ACPI data region shifted by approximately 600 KB between the boot that initiated hibernation and the boot that attempted restoration.
3. ASUS firmware hardcodes fTPM enabled with no BIOS toggle to disable it, and no vendor BIOS update resolved the memory shift.
4. Investigation of upstream kernel changes revealed that an upstream security patch (addressing CVE-2024-49858) altered how the TPM event log is allocated in the EFI boot stub (`drivers/firmware/efi/libstub/tpm.c`).
5. Specifically, the allocation type was changed to `EFI_ACPI_RECLAIM_MEMORY`. Because ACPI reclaim regions are tracked as reserved memory in the E820 table, the wandering TPM event log allocation caused the kernel memory map signature to change across boots, breaking hibernation verification.

---

## The Fix

The fix changes the TPM event log memory allocation in `drivers/firmware/efi/libstub/tpm.c` from `EFI_ACPI_RECLAIM_MEMORY` back to `EFI_LOADER_DATA`:

```c
// drivers/firmware/efi/libstub/tpm.c
- efi_bs_call(allocate_pool, EFI_ACPI_RECLAIM_MEMORY, ...);
+ efi_bs_call(allocate_pool, EFI_LOADER_DATA, ...);
```

Because `EFI_LOADER_DATA` is freed after the bootloader hands off control to the operating system, it does not alter the persistent ACPI/E820 memory map that Linux validates upon waking from swap.

---

## Repository Contents

- `rebuild-hibfix.sh`: Automates fetching the latest CachyOS kernel recipe and config, applying the TPM patch with safety guards, downloading/verifying the matching NVIDIA open kernel module source and patches, computing b2sums, and compiling via `makepkg`.
- `check-hibfix.sh`: Read-only health check comparing the installed hibfix kernel and NVIDIA module versions against stock `linux-cachyos` and `nvidia-utils`.
- `hooks/hibfix-check.hook`: Pacman transaction hook that triggers `check-hibfix.sh` whenever `linux-cachyos` or `nvidia-utils` is updated.
- `systemd/`: Systemd user service (`hibfix-check.service`) and weekly timer (`hibfix-check.timer`) that trigger a desktop notification if the kernel falls behind.
- `makepkg-hibfix.conf`: Build configuration routing download agents through `ghcurl`.
- `ghcurl`: Fallback download wrapper handling CDN connection quirks.
- `linux-cachyos-hibfix.preset`: mkinitcpio preset file for the custom kernel image.
- `refind-*.conf`: Sample boot configurations for rEFInd to maintain stock and LTS fallback entries.

---

## Usage

### 1. Requirements
Ensure the base build dependencies are installed on CachyOS / Arch Linux:
```bash
sudo pacman -S --needed base-devel bc rust-bindgen rust-src git
```

### 2. Building the Kernel
Run the rebuild script:
```bash
./rebuild-hibfix.sh
```
The script will:
1. Fetch the latest CachyOS PKGBUILD and kernel config.
2. Apply the `tpm.c` patch (verifying the target line exists before proceeding).
3. Download and verify the matching NVIDIA open module source and patches with b2 checksums.
4. Compile the packages (`linux-cachyos-hibfix`, `linux-cachyos-hibfix-headers`, and `linux-cachyos-hibfix-nvidia-open`).
5. Output the exact `pacman -U` and `mkinitcpio` commands required for manual installation.

### 3. Verification
Verify that the installed kernel and modules are aligned:
```bash
./check-hibfix.sh
```

### 4. Setting up Automatic Upgrade Alerts
Copy the pacman hook to receive warnings during system updates:
```bash
sudo install -m644 hooks/hibfix-check.hook /etc/pacman.d/hooks/
```

Enable the systemd weekly user timer:
```bash
cp systemd/hibfix-check.* ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now hibfix-check.timer
```

---

## Notes on Safety and Bootloader Configuration
Always keep the stock `linux-cachyos` or `linux-cachyos-lts` kernel installed alongside `linux-cachyos-hibfix`. In your bootloader (such as rEFInd or systemd-boot), configure `hibfix` as the default entry while preserving the stock kernel as a fallback entry. If an upstream update requires a rebuild, the fallback kernel ensures the system remains bootable at all times.
