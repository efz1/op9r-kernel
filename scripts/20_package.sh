#!/usr/bin/env bash
# 20_package.sh -- bundle the build artifacts into one delivery zip.
# Fetches the companion userspace files (manager APK, SUSFS module) from the
# URLs pinned in config/inputs.lock if they are not present yet.
set -euo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
. "$W/config/inputs.lock"
# 00_fetch.sh resolves the latest BakaSU manager URL here; prefer it over the lock.
[ -f "$W/.resolved.env" ] && . "$W/.resolved.env"
DIST="$W/dist"

if [ -n "${OP9R_PROXY_CONF:-}" ]; then PC=(proxychains4 -q -f "$OP9R_PROXY_CONF"); else PC=(); fi

# name the package after the boot image (carries KSU/SUSFS versions + timestamp)
BOOT="$(ls "$DIST"/boot_*.img 2>/dev/null | head -1)" || { echo "no boot_*.img in dist/ -- run 10_build.sh first"; exit 1; }
AK3="$(ls "$DIST"/AnyKernel3_*.zip 2>/dev/null | head -1)"
NAME="$(basename "$BOOT" .img)"; NAME="${NAME#boot_}"

# companion userspace files
mkdir -p "$W/archives"
fetch() { # <url> <dest-basename>
  local url="$1" dest="$W/archives/$2"
  [ -e "$dest" ] && { echo "have  $(basename "$dest")"; return; }
  echo "fetch $(basename "$dest")"; "${PC[@]}" curl -fL --retry 3 -m 600 -o "$dest" "$url"
}
fetch "$KSU_MANAGER_URL"  "$(basename "$KSU_MANAGER_URL")"
fetch "$SUSFS_MODULE_URL" "$(basename "$SUSFS_MODULE_URL")"

PKG="$W/package/$NAME"; rm -rf "$W/package"; mkdir -p "$PKG"
cp "$BOOT" "$AK3" "$DIST/BUILD_INFO.txt" "$DIST/SHA256SUMS" "$DIST/0001-kernel-changes.diff" "$PKG/"
cp "$W/archives/"*.apk "$W/archives/"*.zip "$PKG/" 2>/dev/null || true

cat > "$PKG/README_FIRST.txt" <<'EOF'
OnePlus 9R (lemonades) / OxygenOS 14.0.0.601 kernel
===================================================
Rebuilt from the Tropsi-X r1 source (Stock @ 585d35ad52) that is known to boot
on your device:

  BakaSU  v1.0.0  (kernel-side KSU 35341, matches the manager APK in this package)
  SUSFS   v2.4.0  (4.19 backport + OnePlus/sm8250 fix)
  Baseband Guard kept on
  Identity: uname / /proc/version / uname -v / /proc/config.gz are byte-identical
            to the stock 14.0.0.601 kernel
  Hiding:   no KSU/SUSFS symbols in kallsyms; SUSFS SUS_PATH/MOUNT/KSTAT/MAP,
            OPEN_REDIRECT, SPOOF_UNAME, SPOOF_CMDLINE all compiled in

Package contents
----------------
boot_lemonades_*.img        stock boot image repacked: only the kernel is replaced;
                            ramdisk / dtb / container / vbmeta kept verbatim
AnyKernel3_*.zip            the same kernel as an AK3 flashable zip (TropsiFlasher / recovery)
BakaSU_v1.0.0_35341-*.apk   the matching manager
ksu_module_susfs_*.zip      SUSFS userspace module (provides the ksu_susfs tool)
BUILD_INFO.txt / SHA256SUMS build metadata + checksums
0001-kernel-changes.diff    the full source delta vs the base tree (for review)

Before flashing (important)
---------------------------
1. Back up the current boot partition and copy it to your computer
   (TropsiFlasher / KernelFlasher also have a backup function).
2. Like your previous Tropsi kernel, this requires vbmeta verification to be
   disabled (already done when you flashed Tropsi).

Method A: fastboot (recommended; writes only the current slot's boot,
          does not touch vbmeta / dtbo / vendor_boot)
    fastboot flash boot boot_lemonades_*.img
    fastboot reboot

Method B: flashable zip (exactly like flashing Tropsi)
    Pick AnyKernel3_*.zip in TropsiFlasher, or flash it from recovery.

Post-flash self-check
---------------------
    uname -a
      -> Linux version 4.19.157-perf+ (root@dg02-pool06-kvm75) (clang version 10.0.7 for Android NDK, GNU ld (binutils-2.27-bd24d23f) 2.27.0.20170315) #1 SMP PREEMPT Thu Jun 6 14:53:14 CST 2024
    cat /proc/version                    -> same as above
    zcat /proc/config.gz | grep -c KSU   -> 0
    grep -ciE 'ksu|susfs|bakasu' /proc/kallsyms -> 0
    Install the BakaSU manager -> reports working, kernel version v1.0.0-5a0e8dd6 / 35341

Rollback
--------
    fastboot flash boot boot_backup.img

Differences from Tropsi r1
--------------------------
  * The in-kernel KernelSU is updated to BakaSU 35341 (the root cause of the
    "manager falling behind")
  * Kernel name, builder, compiler string and build time are all set to the stock
    values (Tropsi had -Tropsi-X-Kernel / TropsPk@Tropsi-X-Kernel)
  * kallsyms symbol hiding now matches by name token, so new symbols can't leak
  * vdso32 is linked with ld.bfd (the gold output can't be handled by the same
    binutils' objcopy); functionally identical
  * Everything else (config, drivers, tuning, cmdline) is the same as r1

Note: these only remove kernel-level traces. The unlocked bootloader state and
hardware key attestation are not the kernel's business; run-time mount/file
traces are handled by SUSFS + the manager's per-app unmount config.
EOF

( cd "$W/package" && rm -f "$NAME.zip" && zip -q -r9 -X "$NAME.zip" "$NAME" )
( cd "$W/package/$NAME" && sha256sum boot_*.img AnyKernel3_*.zip *.apk > SHA256SUMS.txt )
( cd "$W/package" && sha256sum "$NAME.zip" > "$NAME.zip.sha256" && cat "$NAME.zip.sha256" )
echo "PACKAGE=$W/package/$NAME.zip"
