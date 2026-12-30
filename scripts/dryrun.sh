#!/usr/bin/env bash
# dryrun.sh -- offline feasibility check on a scratch copy of the kernel tree.
# No network, no kernel compile: patch application + hook/completeness + Kconfig checks.
# Useful after changing the SUSFS patches or the defconfig, before a full build.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
. "$W/config/inputs.lock"
WK=$W/work/kernel
K=arch/arm64/configs/vendor/kona-perf_defconfig          # relative to $WK
SUSFS_PATCH="$W/patches/susfs_patch_to_4.19.patch"
SUSFS_FIX="$W/patches/susfs_fixed.patch"
HOOKS_SH="$W/patches/susfs_inline_hook_patches.sh"
CLEAN_HOOK="$W/patches/clean_hook.sh"
step() { printf '\n===== %s =====\n' "$*"; }
cd_or_die() { cd "$1" || { echo "FATAL: cd $1 failed"; exit 1; }; }

rm -rf "$WK"; mkdir -p "$WK"   # only the export dir; keep $W/work (base, series2) intact
step "1. pristine export of kernel/tropsi-stock @ $KERNEL_REF"
git -C "$W/kernel/tropsi-stock" archive "$KERNEL_REF" | tar -x -C "$WK" || { echo "FATAL: export failed"; exit 1; }
bash "$W/scripts/apply_security_patches.sh" "$WK" || { echo "FATAL: security patch series failed"; exit 1; }
cd_or_die "$WK"

step "2. clean_hook.sh FIRST (it removes drivers/kernelsu, so it must precede KSU wiring)"
bash "$CLEAN_HOOK" 2>&1 | grep -c "^\[+\]" | sed 's/^/cleaned items: /'; test -e drivers/kernelsu && echo "WARN: drivers/kernelsu still present"
echo "exported: $(find . -type f | wc -l) files, $(du -sh . | cut -f1)"

step "3. BakaSU wiring (same edits as its setup.sh, offline)"
ln -sfn ../../../ksu/BakaSU/kernel drivers/kernelsu
grep -q kernelsu drivers/Makefile || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> drivers/Makefile
grep -q 'drivers/kernelsu/Kconfig' drivers/Kconfig || sed -i '/endmenu/i\source "drivers/kernelsu/Kconfig"' drivers/Kconfig
tail -2 drivers/Makefile; grep -n kernelsu drivers/Kconfig
ls -la drivers/kernelsu | sed 's/.*kernelsu -> //'
test -e drivers/kernelsu/../.git && echo "BakaSU .git visible from Kbuild dir: yes"

step "4. defconfig: KSU + SUSFS"
cp "$K" "$K.orig"
cat >> "$K" <<'EOF'
CONFIG_KSU=y
CONFIG_KSU_SUSFS=y
CONFIG_KSU_SUSFS_SUS_PATH=y
CONFIG_KSU_SUSFS_SUS_MOUNT=y
CONFIG_KSU_SUSFS_SUS_KSTAT=y
CONFIG_KSU_SUSFS_SPOOF_UNAME=y
CONFIG_KSU_SUSFS_ENABLE_LOG=y
CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y
CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y
CONFIG_KSU_SUSFS_OPEN_REDIRECT=y
CONFIG_KSU_SUSFS_SUS_MAP=y
CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y
EOF
tail -12 "$K" | tr '\n' ' '; echo

step "5a. SUSFS 4.19 backport -- dry-run first"
patch -p1 --dry-run < "$SUSFS_PATCH" > "$W/work/susfs_dryrun.txt" 2>&1; echo "dry-run rc=$?"
echo "hunks: applied=$(grep -oE '^Hunk #[0-9]+ succeeded' "$W/work/susfs_dryrun.txt" | wc -l)  FAILED=$(grep -oE 'FAILED at [0-9]+' "$W/work/susfs_dryrun.txt" | wc -l)"
grep -E "^Checking file.*(FAILED|can't find)" "$W/work/susfs_dryrun.txt"

step "5b. apply SUSFS backport"
patch -p1 --no-backup-if-mismatch < "$SUSFS_PATCH" > "$W/work/susfs_apply.txt" 2>&1; echo "apply rc=$?"
echo "FAILED hunks: $(grep -oE 'FAILED at [0-9]+' "$W/work/susfs_apply.txt" | wc -l)"
echo "--- .rej files ---"; find . -name "*.rej" | sort
grep -m1 "define SUSFS_VERSION" include/linux/susfs.h

step "5c. OnePlus/sm8250 fix patch"
echo "--- apply ---"; patch -p1 --no-backup-if-mismatch -N < "$SUSFS_FIX" 2>&1 | grep -v "^$" | tail -8
echo "--- .rej files now ---"; find . -name "*.rej" | sort; echo "(end)"

step "5d. SUSFS inline hooks for KernelSU"
bash "$HOOKS_SH" . > "$W/work/inline_hooks.txt" 2>&1; echo "rc=$?"
grep -E "Patched|failed|Skipped" "$W/work/inline_hooks.txt" | head -30

step "5e. hooks required by BakaSU tools/inline_hook_check.mk"
chk() { printf "  %-30s %-24s %s\n" "$1" "$2" "$(grep -q "$3" "$WK/$2" 2>/dev/null && echo OK || echo MISSING)"; }
chk kernel/sys.c_setresuid     kernel/sys.c            ksu_handle_setresuid
chk fs/exec.c_execveat         fs/exec.c               ksu_handle_execveat
chk fs/open.c_faccessat        fs/open.c               ksu_handle_faccessat
chk fs/read_write.c_sys_read   fs/read_write.c         ksu_handle_sys_read
chk fs/stat.c_ksu_handle_stat  fs/stat.c               ksu_handle_stat
chk fs/stat.c_vfs_fstat        fs/stat.c               ksu_handle_vfs_fstat
chk kernel/reboot.c_sys_reboot kernel/reboot.c         ksu_handle_sys_reboot
chk drivers/input.c_input_hook drivers/input/input.c   ksu_handle_input_handle_event
echo "  --- incompatible names (must be absent) ---"
bad() { printf "  %-30s %-24s %s\n" "$1" "$2" "$(grep -wq "$3" "$WK/$2" 2>/dev/null && echo PRESENT-BAD || echo absent-ok)"; }
bad fs/read_write.c_vfs_read    fs/read_write.c         ksu_vfs_read_hook
bad drivers/input.c_ksu_input   drivers/input/input.c   ksu_input_hook
bad fs/exec.c_ksu_execveat      fs/exec.c               ksu_execveat_hook
bad fs/read_write.c_init_rc     fs/read_write.c         ksu_init_rc_hook
bad fs/stat.c_init_rc           fs/stat.c               ksu_init_rc_hook

step "6. Kconfig resolution only (defconfig + olddefconfig, no compile)"
export PATH="$W/toolchain/aosp-clang-src/clang-r416183b/bin:$W/toolchain/aarch64-linux-android-4.9/bin:$W/toolchain/arm-linux-androideabi-4.9/bin:$PATH"
export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-android- CROSS_COMPILE_COMPAT=arm-linux-androideabi- CLANG_TRIPLE=aarch64-linux-gnu-
make O="$W/work/out" vendor/kona-perf_defconfig >/dev/null 2>&1
make O="$W/work/out" olddefconfig >/dev/null 2>&1
echo "--- resolved .config (root/KSU/SUSFS/identity) ---"
grep -E "^CONFIG_(KSU|KSU_SUSFS|KALLSYMS_ALL|THREAD_INFO_IN_TASK|LOCALVERSION|IKCONFIG_PROC|CC_OPTIMIZE|LTO)" "$W/work/out/.config" | sort | tr '\n' ' '; echo
echo "--- requested-but-dropped symbols ---"
for sym in $(grep -oE "^CONFIG_KSU[A-Z_0-9]*" "$K" | sort -u); do grep -q "^$sym=" "$W/work/out/.config" || echo "  DROPPED: $sym"; done; echo "  (end)"
echo "--- KSU version the Kbuild would compute ---"
echo "  KSU_VERSION = 30000 + $(git -C "$W/ksu/BakaSU" rev-list --count HEAD) + 700 = $(( 30000 + $(git -C "$W/ksu/BakaSU" rev-list --count HEAD) + 700 ))"

step "7. leftovers"
find . -name "*.rej" -o -name "*.orig" -o -name "*.bak" | sort | head; echo "(end)"
echo "dryrun done"
