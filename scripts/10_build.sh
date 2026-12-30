#!/usr/bin/env bash
# 10_build.sh -- OnePlus 9R (lemonades) / OxygenOS 14 kernel
#
#   base      : Tropsi-X 'Stock' tree (the kernel the device is known to boot), de-branded
#   root      : BakaSU pinned in config/inputs.lock (default v1.0.0 == manager 35341),
#               SUSFS inline-hook mode
#   susfs     : 4.19 backport + OnePlus/sm8250 fix -- tracked from NonGKI, synced into patches/
#   bb guard  : Baseband Guard LSM (anti-brick protection, same as the base kernel)
#   identity  : uname / /proc/version / /proc/config.gz byte-identical to the stock
#               OOS 14.0.0.601 kernel (values come from the stock boot.img, not guesses)
#
# artifacts  : dist/boot_*.img          stock boot image repacked around the new kernel
#              dist/AnyKernel3_*.zip    same kernel, AK3 package (flasher / recovery)
#              dist/BUILD_INFO.txt, SHA256SUMS, 0001-kernel-changes.diff
#
# Everything offline after 00_fetch.sh; every input is pinned in config/inputs.lock.
set -euo pipefail

W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$W/scripts"

# ----------------------------- knobs -----------------------------------------
# env overrides beat the lock; the lock supplies the defaults
_KSU_REF="${KSU_REF:-}"; _KSUTREE_REF="${KSUTREE_REF:-}"; _KHEADERS_EPOCH="${KHEADERS_EPOCH:-}"; _KHEADERS_REF="${KHEADERS_REF:-}"
_ENABLE_BBG="${ENABLE_BBG:-}"; _JOBS="${JOBS:-}"; _STOCK_BOOT_IMG="${STOCK_BOOT_IMG:-}"
# shellcheck source=/dev/null
. "$W/config/inputs.lock"
# 00_fetch.sh writes the resolved upstream versions here (e.g. the latest BakaSU
# release tag); it overrides the lock's "latest" placeholders when present.
[ -f "$W/.resolved.env" ] && . "$W/.resolved.env"
KSU_REF="${_KSU_REF:-$KSU_REF}"
# if KSU_REF is still the "latest" placeholder (00_fetch.sh has not run yet), resolve it here so
# 10_build.sh also works standalone; in the normal fetch->build flow this is a no-op.
if [ "$KSU_REF" = "latest" ]; then
  _pc=(); [ -n "${OP9R_PROXY_CONF:-}" ] && _pc=(proxychains4 -q -f "$OP9R_PROXY_CONF")
  _r="$("${_pc[@]}" python3 "$SCRIPTS/resolve_bakasu_latest.py" latest 2>/dev/null)" || _r=""
  _t="${_r%%$'\t'*}"
  KSU_REF="${_t:-$KSU_REF_FALLBACK}"
fi                       # BakaSU tag / commit / branch
KSUTREE_REF="${_KSUTREE_REF:-$KERNEL_REF}"            # base tree commit
KHEADERS_EPOCH="${_KHEADERS_EPOCH:-$KHEADERS_EPOCH}"  # fixed kheaders mtimes
KHEADERS_REF="${_KHEADERS_REF:-$KHEADERS_REF}"        # optional: reproduce a past artifact
ENABLE_BBG="${_ENABLE_BBG:-1}"                        # 1 = include Baseband Guard
JOBS="${_JOBS:-$(nproc)}"
STOCK_BOOT_IMG="${_STOCK_BOOT_IMG:-$W/inputs/boot.img}"
# stock identity, verbatim from the OOS 14.0.0.601 boot image
IDENT_USER="root"
IDENT_HOST="dg02-pool06-kvm75"
IDENT_TIMESTAMP="Thu Jun 6 14:53:14 CST 2024"
IDENT_COMPILER="clang version 10.0.7 for Android NDK, GNU ld (binutils-2.27-bd24d23f) 2.27.0.20170315"
EXPECT_RELEASE="4.19.157-perf+"
EXPECT_BANNER="Linux version ${EXPECT_RELEASE} (${IDENT_USER}@${IDENT_HOST}) (${IDENT_COMPILER}) #1 SMP PREEMPT ${IDENT_TIMESTAMP}"
# ------------------------------------------------------------------------------
KSUTREE="$W/kernel/tropsi-stock"
CLANG="$W/toolchain/aosp-clang-src/clang-r416183b"
GCC64="$W/toolchain/aarch64-linux-android-4.9"
GCC32="$W/toolchain/arm-linux-androideabi-4.9"
SUSFS_PATCH="$W/patches/susfs_patch_to_4.19.patch"
SUSFS_FIX="$W/patches/susfs_fixed.patch"
HOOKS_SH="$W/patches/susfs_inline_hook_patches.sh"
CLEAN_HOOK="$W/patches/clean_hook.sh"
TRIKEY_PATCH="$W/patches/trikey_irq_balance.patch"
BBG="$W/misc/Baseband-guard"
AK3="$W/ak3/OP8_AnyKernel3"
KSU_DIR="$W/ksu/BakaSU-$(echo "$KSU_REF" | tr '/' '_')"

BUILD="$W/build"          # wiped on every run
K="$BUILD/kernel"         # patched source tree
OUT="$BUILD/out"          # kernel O= directory
DIST="$W/dist"
DEFCONFIG="arch/arm64/configs/vendor/kona-perf_defconfig"

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die()  { printf '\nFATAL: %s\n' "$*" >&2; exit 1; }
need() { [ -e "$1" ] || die "missing input: $1 (run scripts/00_fetch.sh)"; }
# first 'Linux version ...' banner of a binary; pipefail off because grep -m1 cuts strings short (SIGPIPE)
first_banner() { ( set +o pipefail; strings -n 20 "$1" | grep -m1 '^Linux version' ); }

for p in "$KSUTREE/.git" "$CLANG/bin/clang" "$GCC64/bin/aarch64-linux-android-ld" "$GCC32/bin/arm-linux-androideabi-ld" \
         "$W/ksu/BakaSU/.git" "$SUSFS_PATCH" "$SUSFS_FIX" "$HOOKS_SH" "$CLEAN_HOOK" "$TRIKEY_PATCH" "$AK3/anykernel.sh" "$STOCK_BOOT_IMG"; do
  need "$p"
done
if [ "$ENABLE_BBG" = 1 ]; then need "$BBG/setup.sh"; fi
command -v ccache >/dev/null || die "ccache not installed"
"$CLANG/bin/clang" --version >/dev/null || die "clang does not run on this host"

# ==============================================================================
log "0. prepare"
rm -rf "$BUILD"; mkdir -p "$K" "$OUT" "$DIST" "$W/ccache"
rm -f "$DIST"/boot_*.img "$DIST"/AnyKernel3_*.zip "$DIST"/BUILD_INFO.txt "$DIST"/SHA256SUMS "$DIST"/0001-kernel-changes.diff

log "1. export pristine kernel tree  $(git -C "$KSUTREE" log -1 --format='%h (authored %ad) %s' --date=short "$KSUTREE_REF")"
git -C "$KSUTREE" archive "$KSUTREE_REF" | tar -x -C "$K"

log "1b. LineageOS security backport series  ($(ls "$W/patches/security" | grep -c -E '^[0-9]{4}-.*\.patch$') patches from android_kernel_oneplus_sm8250, see patches/security/series.txt)"
bash "$SCRIPTS/apply_security_patches.sh" "$K"

log "2. BakaSU checkout: $KSU_REF"
if [ ! -e "$KSU_DIR/kernel/Kbuild" ]; then
  rm -rf "$KSU_DIR"
  git -C "$W/ksu/BakaSU" worktree prune
  git -C "$W/ksu/BakaSU" worktree add --detach "$KSU_DIR" "$KSU_REF" >/dev/null
fi
KSU_SHA="$(git -C "$KSU_DIR" rev-parse HEAD)"
KSU_VERSION=$(( 30000 + $(git -C "$KSU_DIR" rev-list --count HEAD) + 700 ))
KSU_TAG="$(git -C "$KSU_DIR" describe --abbrev=0 --tags 2>/dev/null || echo unknown)"
echo "   BakaSU $KSU_SHA  tag=$KSU_TAG  KSU_VERSION=$KSU_VERSION"

# ==============================================================================
log "3. clean_hook.sh (MUST run before wiring KernelSU: it removes drivers/kernelsu)"
( cd "$K" && { bash "$CLEAN_HOOK" || true; } ) | grep -c '^\[+\]' | sed 's/^/   cleaned items: /'

log "4. wire BakaSU into the tree (same edits as its own setup.sh)"
cd "$K"
KSU_LINK="$(python3 -c 'import os,sys;print(os.path.relpath(sys.argv[1],sys.argv[2]))' "$KSU_DIR/kernel" "$K/drivers")"
ln -sfn "$KSU_LINK" drivers/kernelsu
grep -q kernelsu drivers/Makefile || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> drivers/Makefile
grep -q 'drivers/kernelsu/Kconfig' drivers/Kconfig || sed -i '/endmenu/i\source "drivers/kernelsu/Kconfig"' drivers/Kconfig
[ -e drivers/kernelsu/Kbuild ] || die "drivers/kernelsu symlink broken"
[ -e drivers/kernelsu/../.git ] || die "BakaSU .git not visible from its kernel dir (Kbuild refuses to build)"
echo "   drivers/kernelsu -> $KSU_LINK"

# ==============================================================================
log "5. defconfig: KSU + SUSFS (+ BBG), stock LOCALVERSION"
sed -i 's/^CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION="-perf"/' "$DEFCONFIG"
cat >> "$DEFCONFIG" <<'EOF'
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
CONFIG_SECURITY_DMESG_RESTRICT=y
EOF
if [ "$ENABLE_BBG" = 1 ]; then echo "CONFIG_BBG=y" >> "$DEFCONFIG"; fi
echo "   defconfig lines: $(grep -c . "$DEFCONFIG")"

# ==============================================================================
log "6. SUSFS 4.19 backport (v2.4.0) + OnePlus/sm8250 fix"
patch -p1 --no-backup-if-mismatch -N < "$SUSFS_PATCH" > "$BUILD/susfs_apply.log" 2>&1 || true
echo "   hunks applied: $(grep -c 'succeeded' "$BUILD/susfs_apply.log")   FAILED: $(grep -c 'FAILED at' "$BUILD/susfs_apply.log" || true)"
REJ="$(find . -name '*.rej' | sort | tr '\n' ' ')"
echo "   rejects: ${REJ:-none}"
case "$REJ" in
  "") ;;
  "./fs/namespace.c.rej ./fs/notify/fdinfo.c.rej ")
     patch -p1 --no-backup-if-mismatch -N < "$SUSFS_FIX" > "$BUILD/susfs_fix.log" 2>&1
     if grep -q 'FAILED' "$BUILD/susfs_fix.log"; then die "OnePlus fix patch did not apply: $(cat "$BUILD/susfs_fix.log")"; fi
     rm -f fs/namespace.c.rej fs/notify/fdinfo.c.rej ;;
  *) die "unexpected SUSFS rejects: $REJ" ;;
esac
for s in CL_COPY_MNT_NS susfs_is_current_ksu_domain; do grep -q -w "$s" fs/namespace.c || die "fs/namespace.c lacks $s"; done
{ grep -q 'CONFIG_KSU_SUSFS_SUS_KSTAT' fs/notify/fdinfo.c && grep -q 'CONFIG_KSU_SUSFS_SUS_MOUNT' fs/notify/fdinfo.c; } || die "fs/notify/fdinfo.c incomplete"
SUSFS_VERSION="$(grep '#define SUSFS_VERSION' include/linux/susfs.h | awk -F'"' '{print $2}')"
echo "   SUSFS $SUSFS_VERSION  (fs/susfs.c $(stat -c%s fs/susfs.c) bytes)"
python3 "$SCRIPTS/patch_kallsyms_hide.py" scripts/kallsyms.c | sed 's/^/   /'

log "7. SUSFS inline hooks for KernelSU"
bash "$HOOKS_SH" . > "$BUILD/hooks.log" 2>&1 || true
for f in fs/exec.c fs/open.c fs/read_write.c fs/stat.c drivers/input/input.c kernel/reboot.c kernel/sys.c; do
  grep -q "^\[+\] $f Patched!" "$BUILD/hooks.log" || die "inline hook missing for $f: $(grep "$f" "$BUILD/hooks.log" | tr '\n' ' ')"
done
chk() { grep -q "$2" "$1" || die "BakaSU hook check failed: '$2' not found in $1"; }
bad() { if grep -wq "$2" "$1"; then die "BakaSU incompatible hook '$2' present in $1"; fi; }
# mirrors tools/inline_hook_check.mk of BakaSU
chk kernel/sys.c ksu_handle_setresuid;      chk fs/exec.c ksu_handle_execveat
chk fs/open.c ksu_handle_faccessat;          chk fs/read_write.c ksu_handle_sys_read
chk fs/stat.c ksu_handle_stat;               chk fs/stat.c ksu_handle_vfs_fstat
chk kernel/reboot.c ksu_handle_sys_reboot;   chk drivers/input/input.c ksu_handle_input_handle_event
bad fs/read_write.c ksu_vfs_read_hook;       bad drivers/input/input.c ksu_input_hook
bad fs/exec.c ksu_execveat_hook;             bad fs/read_write.c ksu_init_rc_hook
bad fs/stat.c ksu_init_rc_hook
echo "   all 8 required hooks present, no incompatible hooks"

# ==============================================================================
log "7b. tri_state_key IRQ depth fix"
patch -p1 --no-backup-if-mismatch -N < "$TRIKEY_PATCH" > "$BUILD/trikey_fix.log" 2>&1
if grep -q "FAILED\|Hunk.*FAILED" "$BUILD/trikey_fix.log"; then
  die "tri_state_key IRQ fix did not apply: $(cat "$BUILD/trikey_fix.log")"
fi
grep -q "irqs_disabled" drivers/misc/tri_state_key/oplus_tri_key.h || die "trikey patch missing irqs_disabled field"
grep -q "tri_key_irq_lock" drivers/misc/tri_state_key/oplus_tri_key.c || die "trikey patch missing spinlock"
echo "   applied cleanly"

# ==============================================================================
if [ "$ENABLE_BBG" = 1 ]; then
  log "8. Baseband Guard (offline replica of its setup.sh, pre-5.1 SELinux path)"
  cp -r "$BBG" Baseband-guard; rm -rf Baseband-guard/.git
  ln -sfn ../Baseband-guard security/baseband-guard
  grep -q 'baseband-guard/baseband_guard.o' security/Makefile || printf '\nobj-$(CONFIG_BBG) += baseband-guard/\n' >> security/Makefile
  if ! grep -q 'security/baseband-guard/Kconfig' security/Kconfig; then
    awk '{ a[NR]=$0 } END { last=0; for(i=1;i<=NR;i++) if (a[i] ~ /^endmenu[[:space:]]*$/) last=i;
      for(i=1;i<=NR;i++){ if(i==last) print "source \"security/baseband-guard/Kconfig\""; print a[i]; } }' \
      security/Kconfig > security/Kconfig.tmp && mv security/Kconfig.tmp security/Kconfig
  fi
  cat Baseband-guard/sepatch.txt >> security/selinux/Makefile
  sed -i '/#include "avc.h"/a #ifndef BBG_USE_DEFINE_LSM\n#include "bbg_tracing.h"\n#endif' security/selinux/include/objsec.h
  sed -i '/u32 sockcreate_sid[;]*/a #ifndef BBG_USE_DEFINE_LSM\n\tstruct bbg_cred_security_struct  bbg_cred; /* bbg cred security */\n#endif' security/selinux/include/objsec.h
  ln -sfn ../../../Baseband-guard/tracing/tracing.h security/selinux/include/bbg_tracing.h
  [ -e security/selinux/include/bbg_tracing.h ] || die "bbg_tracing.h symlink broken"
  { grep -q BBG_USE_DEFINE_LSM security/selinux/Makefile && grep -q bbg_cred security/selinux/include/objsec.h; } || die "BBG selinux glue incomplete"
fi

# ==============================================================================
log "9. identity: stock uname / /proc/version / /proc/config.gz"
python3 - "$STOCK_BOOT_IMG" "$BUILD/stock_Image" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
ks, _, _, _, _, _, _, ps, hv, _ = struct.unpack_from('<10I', d, 8)
assert d[ps + 56:ps + 60] == b'ARMd', "stock kernel is not a raw arm64 Image"
open(sys.argv[2], 'wb').write(d[ps:ps + ks])
PY
bash scripts/extract-ikconfig "$BUILD/stock_Image" > "$BUILD/stock.config"
grep -q '^CONFIG_IKCONFIG=y' "$BUILD/stock.config" || die "could not extract the stock kernel config"
cp "$BUILD/stock.config" arch/arm64/configs/vendor/oplus-stock_defconfig
STOCK_BANNER="$(first_banner "$BUILD/stock_Image")"
[ "$STOCK_BANNER" = "$EXPECT_BANNER" ] || die "stock banner in boot.img differs from the identity block: $STOCK_BANNER"
sed -i 's/^NAME = .*/NAME = "People'"'"'s Front"/; s/^export KBUILD_BUILD_USER ?= .*/export KBUILD_BUILD_USER ?= root/; s/^export KBUILD_BUILD_HOST ?= .*/export KBUILD_BUILD_HOST ?= dg02-pool06-kvm75/' Makefile
printf '+' > .scmversion
# the base tree deleted the `res="$res${scm:++}"` line from scripts/setlocalversion to drop
# the '+' from its own version; restore it so .scmversion yields the stock '4.19.157-perf+'
python3 "$SCRIPTS/fix_setlocalversion.py" scripts/setlocalversion | sed 's/^/   /'
python3 - <<'PY'
p = 'scripts/mkcompile_h'
lines = open(p).read().split('\n')
i = next(n for n, l in enumerate(lines) if l.startswith('  CC_VERSION=$($CC -v'))
j = next(n for n, l in enumerate(lines) if l.startswith("  printf '#define LINUX_COMPILER"))
assert j == i + 3, 'mkcompile_h: unexpected layout'
new = ['  if [ -n "$KBUILD_COMPILER_STRING" ]; then',
       '    printf \'#define LINUX_COMPILER "%s"\\n\' "$KBUILD_COMPILER_STRING"',
       '  else'] + lines[i:j + 1] + ['  fi']
lines[i:j + 1] = new
open(p, 'w').write('\n'.join(lines))
PY
echo "   stock banner verified: $STOCK_BANNER"
echo "   residual brand strings: $(grep -rIl -i 'tropsi' --include=Makefile --include='*.mk' --include='*defconfig' --include=Kconfig --include='*.sh' . | tr '\n' ' ')"

# ==============================================================================
log "10. record the full source delta vs the base tree (for CI / review)"
export GIT_DIR="$KSUTREE/.git" GIT_WORK_TREE="$K" GIT_INDEX_FILE="$BUILD/tmp.index"
git read-tree "$KSUTREE_REF"
git add -A -f
git diff --cached "$KSUTREE_REF" -- . > "$DIST/0001-kernel-changes.diff" || true
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
echo "   $(grep -c '^diff --git' "$DIST/0001-kernel-changes.diff") files changed, patch $(stat -c%s "$DIST/0001-kernel-changes.diff") bytes"

# ==============================================================================
log "11. configure"
export PATH="$CLANG/bin:$GCC64/bin:$GCC32/bin:$PATH"
export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-android-
export CROSS_COMPILE_COMPAT=arm-linux-androideabi-
export CLANG_TRIPLE=aarch64-linux-gnu-
export KBUILD_BUILD_USER="$IDENT_USER" KBUILD_BUILD_HOST="$IDENT_HOST"
export KBUILD_BUILD_TIMESTAMP="$IDENT_TIMESTAMP" KBUILD_BUILD_VERSION=1
export KBUILD_COMPILER_STRING="$IDENT_COMPILER"
export CCACHE_DIR="$W/ccache" CCACHE_MAXSIZE=12G CCACHE_NOHASHDIR=true
# kheaders reproducibility: gen_kheaders.sh tars the headers with cpio COPY times, so every
# build would differ. Pin them -- by default to a fixed epoch (self-contained); set
# KHEADERS_REF to a past boot image to reproduce that artifact's exact tar mtimes instead.
export OP9R_KHEADERS_EPOCH="$KHEADERS_EPOCH"
export OP9R_KHEADERS_REF="$KHEADERS_REF"
export OP9R_SCRIPTS="$SCRIPTS"
unset LOCALVERSION 2>/dev/null || true
unset SOURCE_DATE_EPOCH 2>/dev/null || true
# vdso32 is linked with ld.bfd: the AOSP binutils default (gold) produces an ELF layout that
# the same binutils' objcopy -S rejects ("Not enough room for program headers").
MK=(make -C "$K" O="$OUT" CC="ccache clang" LD_COMPAT=arm-linux-androideabi-ld.bfd)
"${MK[@]}" vendor/kona-perf_defconfig >/dev/null || die "defconfig failed"
"${MK[@]}" olddefconfig >/dev/null || die "olddefconfig failed"

# hook the kheaders mtime fixer into gen_kheaders.sh (it runs right after the tar is made)
sed -i 's|^tar -Jcf \$tarfile -C \$cpio_dir/ . > /dev/null$|tar -Jcf \$tarfile -C \$cpio_dir/ . > /dev/null\npython3 \$OP9R_SCRIPTS/fix_kheaders_tar.py \$tarfile \$OP9R_KHEADERS_EPOCH \$OP9R_KHEADERS_REF|' kernel/gen_kheaders.sh
grep -q "fix_kheaders_tar.py" kernel/gen_kheaders.sh || die "gen_kheaders.sh fixer hook failed"

for s in CONFIG_KSU=y CONFIG_KSU_SUSFS=y CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y CONFIG_KSU_SUSFS_SPOOF_UNAME=y CONFIG_KALLSYMS_ALL=y CONFIG_SECURITY_DMESG_RESTRICT=y; do
  grep -q "^$s$" "$OUT/.config" || die "$s not set in .config"
done
if [ "$ENABLE_BBG" = 1 ]; then grep -q '^CONFIG_BBG=y$' "$OUT/.config" || die "CONFIG_BBG not set"; fi
if grep -q '^CONFIG_KSU_TRACEPOINT_HOOK=y\|^CONFIG_KSU_MANUAL_HOOK=y' "$OUT/.config"; then die "wrong hook mode selected"; fi
echo "   hook mode: SUSFS inline, $(grep -c '^CONFIG_KSU_SUSFS_.*=y' "$OUT/.config") SUSFS options"

# ==============================================================================
log "12. build Image.gz  (clang $($CLANG/bin/clang --version | sed -n 's/.*clang version \([0-9.]*\).*/\1/p'), -j$JOBS)"
T0=$SECONDS
KFLAG=(); [ "${KEEP_GOING:-0}" = 1 ] && KFLAG=(-k)   # dev aid: collect every compile error in one pass
if [ "$ENABLE_BBG" = 1 ]; then
  "${MK[@]}" -j"$JOBS" "${KFLAG[@]}" security/selinux/ > "$BUILD/build_selinux.log" 2>&1 || { tail -40 "$BUILD/build_selinux.log"; die "security/selinux/ build failed"; }
fi
set +e
"${MK[@]}" -j"$JOBS" "${KFLAG[@]}" Image.gz > "$BUILD/build.log" 2>&1
RC=$?
set -e
echo "   rc=$RC  $(( (SECONDS-T0)/60 ))m$(( (SECONDS-T0)%60 ))s"
if [ $RC -ne 0 ]; then
  grep -n -E "error:|Error [0-9]|undefined reference|fatal" "$BUILD/build.log" | head -40
  echo "----- last 40 lines of $BUILD/build.log -----"; tail -40 "$BUILD/build.log"
  die "kernel build failed"
fi
IMG="$OUT/arch/arm64/boot/Image"; IMGZ="$OUT/arch/arm64/boot/Image.gz"
[ -f "$IMG" ] && [ -f "$IMGZ" ] || die "Image missing"
echo "   Image=$(stat -c%s "$IMG") bytes  Image.gz=$(stat -c%s "$IMGZ") bytes  compiler warnings=$(grep -c 'warning:' "$BUILD/build.log" || true)"

# ==============================================================================
log "13. verify identity + hiding (offline)"
REL="$(cat "$OUT/include/config/kernel.release")"
[ "$REL" = "$EXPECT_RELEASE" ] || die "kernel.release is '$REL', expected '$EXPECT_RELEASE'"
BANNER="$(first_banner "$OUT/vmlinux")"
if [ "$BANNER" != "$EXPECT_BANNER" ]; then echo "   got   : $BANNER"; echo "   expect: $EXPECT_BANNER"; die "banner mismatch"; fi
UTS_V="$(sed -n 's/.*define UTS_VERSION "\(.*\)"/\1/p' "$OUT/include/generated/compile.h")"
echo "   uname -r      : $REL"
echo "   uname -v      : $UTS_V"
echo "   /proc/version : $BANNER"
zcat "$OUT/kernel/config_data.gz" | cmp -s - "$BUILD/stock.config" || die "/proc/config.gz payload != stock config"
echo "   /proc/config.gz: byte-identical to the stock kernel's ($(stat -c%s "$BUILD/stock.config") bytes)"
python3 "$SCRIPTS/kallsyms_check.py" "$OUT/vmlinux" "$OUT/System.map" '(?i)(^|[^a-z0-9])(ksud?|kernelsu|bakasu|susfs)([^a-z0-9]|$)' | sed 's/^/   /' || die "kallsyms still exposes root symbols"
if grep -a -q -i -E 'tropsi|tropspk' "$OUT/vmlinux"; then die "brand string survived in vmlinux"; fi
echo "   no brand strings in the image"

# ==============================================================================
log "14. boot.img (compact repack around the new kernel)"
STAMP="$(date +%Y%m%d-%H%M)"
BASE="lemonades_OOS14_4.19.157_BakaSU${KSU_VERSION}_SUSFS${SUSFS_VERSION}_${STAMP}"
KERNEL_FOR_BOOT="$IMGZ"
python3 "$SCRIPTS/bootimg_repack.py" "$STOCK_BOOT_IMG" "$KERNEL_FOR_BOOT" "$DIST/boot_${BASE}.img" | sed 's/^/   /' || die "boot.img repack failed"
python3 - "$STOCK_BOOT_IMG" "$DIST/boot_${BASE}.img" <<'EOF' | sed 's/^/   /'
import sys
a = open(sys.argv[1], 'rb').read()
b = open(sys.argv[2], 'rb').read()
if len(a) != len(b):
    print("boot.img length differs from stock: %d vs %d" % (len(b), len(a)))
    sys.exit(1)
diff = sum(1 for off in range(0, len(a), 1 << 20)
           for x, y in zip(a[off:off + (1 << 20)], b[off:off + (1 << 20)]) if x != y)
first = next(i for i in range(len(a)) if a[i] != b[i])
last = max(i for i in range(len(a) - 1, -1, -1) if a[i] != b[i])
print("boot.img: same length as stock, %d bytes differ, changed range 0x%x..0x%x" % (diff, first, last))
EOF
echo "   kernel in boot.img: $(basename "$KERNEL_FOR_BOOT") ($(stat -c%s "$KERNEL_FOR_BOOT") bytes)"

log "15. AnyKernel3 zip"
STAGE="$BUILD/ak3"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -r "$AK3/META-INF" "$AK3/tools" "$AK3/LICENSE" "$STAGE/"
cp "$IMGZ" "$STAGE/Image.gz"
cat > "$STAGE/anykernel.sh" <<EOF
### AnyKernel setup
# begin properties
properties() { '
kernel.string=${EXPECT_RELEASE}
do.devicecheck=0
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
supported.versions=
supported.patchlevels=
'; } # end properties

# shell variables
BLOCK=boot;
IS_SLOT_DEVICE=auto;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

## AnyKernel methods (DO NOT CHANGE)
. tools/ak3-core.sh;

## AnyKernel boot install
dump_boot;

vbmeta_disable_verification;

write_boot;
## end boot install
EOF
( cd "$STAGE" && zip -q -r9 "$DIST/AnyKernel3_${BASE}.zip" . )

# ==============================================================================
log "16. BUILD_INFO + checksums"
{
  echo "OnePlus 9R (lemonades) kernel for OxygenOS 14.0.0.601 -- built $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "kernel release   : $REL"
  echo "uname -v         : $UTS_V"
  echo "/proc/version    : $BANNER"
  echo "base tree        : Tropsi_X_Kernel_SM8250 'Stock' @ $KSUTREE_REF (de-branded; see 0001-kernel-changes.diff)"
  echo "BakaSU           : $KSU_REF @ $KSU_SHA (KSU $KSU_VERSION)"
  _nongki="$(awk '/NonGKI_Kernel_Build_2nd/{print $2; exit}' "$W/SOURCES.txt" 2>/dev/null)"
  echo "SUSFS            : $SUSFS_VERSION (4.19 backport @ NonGKI ${_nongki:-unknown}, synced into patches/)"
  if [ "$ENABLE_BBG" = 1 ]; then echo "Baseband Guard   : enabled @ $(git -C "$BBG" rev-parse --short HEAD)"; else echo "Baseband Guard   : disabled"; fi
  echo "hook mode        : SUSFS inline (CONFIG_KSU=y, CONFIG_KSU_SUSFS=y)"
  echo "toolchain        : $($CLANG/bin/clang --version | head -1)"
  echo "defconfig delta  : $(diff <(git -C "$KSUTREE" show "$KSUTREE_REF:$DEFCONFIG") "$K/$DEFCONFIG" | grep -c '^[<>]') lines vs the base tree"
  echo "hiding           : HIDE_KSU_SUSFS_SYMBOLS (kallsyms clean), SPOOF_UNAME, SPOOF_CMDLINE_OR_BOOTCONFIG, SUS_PATH/MOUNT/KSTAT/MAP, OPEN_REDIRECT"
  echo "/proc/config.gz  : byte-identical to the stock OOS 14.0.0.601 kernel"
  echo "boot.img         : compact repack around the new kernel (Image.gz); sections repositioned, container/vbmeta verbatim, footer updated"
  echo "flashing         : 'fastboot flash boot <img>' (vbmeta verification must already be disabled -- it is, from the previous kernel) or flash the AnyKernel3 zip"
} > "$DIST/BUILD_INFO.txt"
( cd "$DIST" && sha256sum boot_*.img AnyKernel3_*.zip > SHA256SUMS )
echo; echo "DONE -- build $(( (SECONDS-T0)/60 ))m$(( (SECONDS-T0)%60 ))s -- artifacts in $DIST"; ls -la "$DIST" | sed 's/^/   /'; echo; cat "$DIST/BUILD_INFO.txt"
