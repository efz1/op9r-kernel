#!/usr/bin/env bash
# 00_fetch.sh -- download every input the OnePlus 9R (lemonades) build needs.
#
# Inputs are pinned in config/inputs.lock. Two of them TRACK UPSTREAM and are
# resolved to their newest version here:
#   * BakaSU        -- latest release (kernel + manager come from the same release)
#   * SUSFS backport-- latest NonGKI_Kernel_Build_2nd / _Kernel_Patches, synced into patches/
# The rest (kernel tree, toolchain, BBG, AK3, boot image) are pinned.
#
# Network:
#   * On GitHub CI this runs with direct egress -- nothing to configure.
#   * Locally behind a proxy, set OP9R_PROXY_CONF to a proxychains config file
#     (e.g. OP9R_PROXY_CONF=/path/to/p.conf) and every fetch is wrapped in it.
#
# Idempotent: pinned checkouts are kept as-is; the tracking ones are refreshed to
# latest. Pass REFRESH=1 to re-clone everything from scratch.
set -uo pipefail

W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# an environment KSU_REF (e.g. a workflow_dispatch input) overrides the lock
_KSU_REF_ENV="${KSU_REF:-}"
# shellcheck source=/dev/null
. "$W/config/inputs.lock"
[ -n "$_KSU_REF_ENV" ] && KSU_REF="$_KSU_REF_ENV"

if [ -n "${OP9R_PROXY_CONF:-}" ]; then PC=(proxychains4 -q -f "$OP9R_PROXY_CONF"); else PC=(); fi
REFRESH="${REFRESH:-0}"

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }

# clone <dir> <url> [extra git args...] -- clone if absent, keep if present
clone() {
  local dir="$1" url="$2"; shift 2
  if [ "$REFRESH" = "1" ]; then rm -rf "$W/$dir"; fi
  if [ -e "$W/$dir/.git" ] && git -C "$W/$dir" rev-parse HEAD >/dev/null 2>&1; then
    log "KEEP  $dir (already at $(git -C "$W/$dir" rev-parse --short HEAD))"
    return 0
  fi
  rm -rf "$W/$dir"
  local attempt
  for attempt in 1 2 3; do
    log "CLONE $dir  <- $url $*  (attempt $attempt)"
    if "${PC[@]}" git clone -q --progress "$@" "$url" "$W/$dir"; then
      log "OK    $dir @ $(git -C "$W/$dir" rev-parse --short HEAD)"
      return 0
    fi
    log "FAIL  $dir (attempt $attempt), retrying in 10s"
    rm -rf "$W/$dir"; sleep 10
  done
  log "GIVEUP $dir"
  return 1
}

# track <dir> <url> <branch> -- clone if absent, else refresh to the branch latest
track() {
  local dir="$1" url="$2" branch="$3"
  if [ "$REFRESH" = "1" ]; then rm -rf "$W/$dir"; fi
  if [ -e "$W/$dir/.git" ]; then
    if "${PC[@]}" git -C "$W/$dir" fetch -q origin "$branch" \
       && "${PC[@]}" git -C "$W/$dir" checkout -q "$branch" 2>/dev/null \
       && "${PC[@]}" git -C "$W/$dir" reset -q --hard "origin/$branch"; then
      log "TRACK $dir -> $(git -C "$W/$dir" rev-parse --short HEAD) (origin/$branch)"
      return 0
    fi
    log "FAIL  track $dir, re-cloning"
    rm -rf "$W/$dir"
  fi
  clone "$dir" "$url" --depth=1 --single-branch -b "$branch"
}

# fetch <dest> <url> [expected sha256]
fetch() {
  local dest="$1" url="$2" want="${3:-}"
  if [ -z "$url" ]; then log "SKIP  $dest (no URL set)"; return 0; fi
  if [ -e "$dest" ] && [ -n "$want" ] && [ "$(sha256sum "$dest" | awk '{print $1}')" = "$want" ]; then
    log "SKIP  $dest (sha256 ok)"; return 0
  fi
  mkdir -p "$(dirname "$dest")"
  log "GET   $dest  <- $url"
  "${PC[@]}" curl -fL --retry 3 -m 900 -o "$dest" "$url" || { log "FAIL  $dest"; return 1; }
  if [ -n "$want" ]; then
    local got; got="$(sha256sum "$dest" | awk '{print $1}')"
    if [ "$got" != "$want" ]; then log "BAD   $dest sha256 $got != $want"; return 1; fi
    log "OK    $dest sha256 verified"
  fi
}

rc=0

# ==============================================================================
# BakaSU -- track upstream. Resolve the newest release; kernel and manager both
# come from it so their version codes match. Fall back to the pinned baseline.
# ==============================================================================
resolved="$("${PC[@]}" python3 "$W/scripts/resolve_bakasu_latest.py" "$KSU_REF" 2>/dev/null)" || resolved=""
ksu_tag="${resolved%%$'\t'*}"
ksu_apk="${resolved##*$'\t'}"
# helper returned nothing -> keep KSU_REF (the override, or "latest")
[ -n "$ksu_tag" ] || ksu_tag="$KSU_REF"
# "latest" is not a worktree-usable ref -> fall back to the pinned baseline tag
if [ "$ksu_tag" = "latest" ]; then ksu_tag="$KSU_REF_FALLBACK"; log "BakaSU: 'latest' unresolved, using fallback $ksu_tag"; fi
[ -n "$ksu_apk" ] || { ksu_apk="$KSU_MANAGER_URL_FALLBACK"; log "BakaSU: using fallback manager URL"; }
log "BakaSU release: $ksu_tag"
{
  echo "# resolved by 00_fetch.sh $(date -u +%Y-%m-%dT%H:%M:%SZ) -- sourced by 10_build.sh / 20_package.sh"
  echo "KSU_REF=$ksu_tag"
  echo "KSU_MANAGER_URL=$ksu_apk"
} > "$W/.resolved.env"

# BakaSU needs full history (its Kbuild counts commits for the version code).
if [ -e "$W/ksu/BakaSU/.git" ] && [ "$REFRESH" != "1" ]; then
  "${PC[@]}" git -C "$W/ksu/BakaSU" fetch -q --tags origin || rc=1
  "${PC[@]}" git -C "$W/ksu/BakaSU" checkout -q "$ksu_tag" 2>/dev/null \
    || { "${PC[@]}" git -C "$W/ksu/BakaSU" checkout -q "$KSU_REF" || rc=1; }
  log "BakaSU @ $(git -C "$W/ksu/BakaSU" rev-parse --short HEAD) ($ksu_tag)"
else
  rm -rf "$W/ksu/BakaSU"
  clone ksu/BakaSU "$KSU_REPO" || rc=1
fi

# ==============================================================================
# SUSFS backport -- track upstream from the NonGKI repos, then refresh patches/.
# ==============================================================================
track upstream/NonGKI_Kernel_Build_2nd "$NONGKI_BUILD_REPO" "$NONGKI_BUILD_REF" || rc=1
track upstream/NonGKI_Kernel_Patches   "$NONGKI_PATCHES_REPO" "$NONGKI_PATCHES_REF" || rc=1

mkdir -p "$W/patches"
cp "$W/upstream/NonGKI_Kernel_Build_2nd/Patches/Patch/susfs_patch_to_4.19.patch" "$W/patches/susfs_patch_to_4.19.patch" \
  && cp "$W/upstream/NonGKI_Kernel_Build_2nd/Patches/susfs_inline_hook_patches.sh" "$W/patches/susfs_inline_hook_patches.sh" \
  && cp "$W/upstream/NonGKI_Kernel_Build_2nd/Bin/clean_hook.sh" "$W/patches/clean_hook.sh" \
  && cp "$W/upstream/NonGKI_Kernel_Patches/tropspk_oos/susfs_fixed.patch" "$W/patches/susfs_fixed.patch" \
  && log "patches/ synced from NonGKI upstream" \
  || { log "FAIL  syncing patches/ from NonGKI"; rc=1; }

# ==============================================================================
# Pinned inputs.
# ==============================================================================
# kernel source (pinned commit)
clone kernel/tropsi-stock "$KERNEL_REPO" --no-single-branch || rc=1
if ! git -C "$W/kernel/tropsi-stock" cat-file -e "${KERNEL_REF}^{commit}" 2>/dev/null; then
  log "fetching pinned kernel commit $KERNEL_REF"
  "${PC[@]}" git -C "$W/kernel/tropsi-stock" fetch -q --depth=1 origin "$KERNEL_REF" || rc=1
fi

# toolchain (official AOSP prebuilts, pinned branch)
clone toolchain/aosp-clang-src          "$CLANG_REPO" --depth=1 --single-branch -b "$TOOLCHAIN_REF" || rc=1
clone toolchain/aarch64-linux-android-4.9 "$GCC64_REPO" --depth=1 --single-branch -b "$TOOLCHAIN_REF" || rc=1
clone toolchain/arm-linux-androideabi-4.9 "$GCC32_REPO" --depth=1 --single-branch -b "$TOOLCHAIN_REF" || rc=1

# LSM + packer (pinned commits)
clone misc/Baseband-guard "$BBG_REPO" --depth=1 || rc=1
clone ak3/OP8_AnyKernel3  "$AK3_REPO" --depth=1 || rc=1
git -C "$W/misc/Baseband-guard" checkout -q "$BBG_REF" 2>/dev/null || true
git -C "$W/ak3/OP8_AnyKernel3"  checkout -q "$AK3_REF" 2>/dev/null || true

# stock boot image (zstd release asset -> inputs/boot.img)
if [ -z "$BOOT_IMG_URL" ]; then
  log "SKIP  boot.img (BOOT_IMG_URL not set -- or point STOCK_BOOT_IMG at a local copy)"
else
  fetch "$W/inputs/boot.img.zst" "$BOOT_IMG_URL" "$BOOT_IMG_ZST_SHA256" || rc=1
  if [ -e "$W/inputs/boot.img.zst" ]; then
    if [ ! -e "$W/inputs/boot.img" ] || [ -z "$BOOT_IMG_SHA256" ] \
       || [ "$(sha256sum "$W/inputs/boot.img" 2>/dev/null | awk '{print $1}')" != "$BOOT_IMG_SHA256" ]; then
      log "UNZST inputs/boot.img"
      zstd -d -f -q "$W/inputs/boot.img.zst" -o "$W/inputs/boot.img" || { log "FAIL  decompress boot.img"; rc=1; }
      if [ -n "$BOOT_IMG_SHA256" ]; then
        got="$(sha256sum "$W/inputs/boot.img" | awk '{print $1}')"
        [ "$got" = "$BOOT_IMG_SHA256" ] && log "OK    inputs/boot.img sha256 verified" \
          || { log "BAD   inputs/boot.img sha256 $got != $BOOT_IMG_SHA256"; rc=1; }
      fi
    else
      log "SKIP  inputs/boot.img (sha256 ok)"
    fi
  fi
fi

# ==============================================================================
# Record exact revisions.
# ==============================================================================
{
  echo "# fetched $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  for d in kernel/tropsi-stock ksu/BakaSU upstream/NonGKI_Kernel_Build_2nd \
           upstream/NonGKI_Kernel_Patches misc/Baseband-guard ak3/OP8_AnyKernel3 \
           toolchain/aosp-clang-src toolchain/aarch64-linux-android-4.9 \
           toolchain/arm-linux-androideabi-4.9; do
    [ -e "$W/$d/.git" ] && printf '%-45s %s\n' "$d" "$(git -C "$W/$d" rev-parse HEAD)"
  done
  [ -e "$W/inputs/boot.img" ] && printf '%-45s %s\n' "inputs/boot.img" "$(sha256sum "$W/inputs/boot.img" | awk '{print $1}')"
} > "$W/SOURCES.txt"
log "DONE rc=$rc -- see $W/SOURCES.txt and $W/.resolved.env"
exit $rc
