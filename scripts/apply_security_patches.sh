#!/usr/bin/env bash
# apply_security_patches.sh -- backport the LineageOS (android_kernel_oneplus_sm8250)
# security fixes onto the exported Tropsi-X stock tree.
#
# usage: apply_security_patches.sh <kernel-tree>      (run from anywhere; non-interactive)
#        SKIP_SECURITY_PATCHES=1 ...                  skip entirely (NOT recommended)
#        SECURITY_PATCH_SET=none                      same as above
#
# The series in patches/security/ is `git format-patch` output of the `security`
# branch (base e35451c + the cherry-picked/hand-ported fixes), ordered so that every
# patch applies with `git apply` (no fuzz, no 3-way merge). A patch that no longer
# applies is a hard error: the tree would silently lose a fix otherwise.
#
# Why patches instead of a git merge: the build exports the base tree with
# `git archive` into a plain directory (no .git), so the series has to be applied
# with `git apply`, exactly like the SUSFS/trikey patches.
set -euo pipefail

W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERIES="$W/patches/security"
K="${1:-}"

if [ "${SKIP_SECURITY_PATCHES:-0}" = 1 ] || [ "${SECURITY_PATCH_SET:-lineage}" = none ]; then
  echo "security patches: SKIPPED (SKIP_SECURITY_PATCHES=1)"
  exit 0
fi
[ -n "$K" ] || { echo "usage: $0 <kernel-tree>" >&2; exit 2; }
[ -d "$K" ] || { echo "security patches: '$K' is not a directory" >&2; exit 2; }
[ -f "$K/Makefile" ] || { echo "security patches: '$K' does not look like a kernel tree" >&2; exit 2; }
K="$(cd "$K" && pwd)"
[ -d "$SERIES" ] || { echo "security patches: $SERIES missing" >&2; exit 2; }

cd "$K"
# $K normally sits inside this repository's work tree (build/, work/). git apply would then
# discover the enclosing repo and silently ignore every path "outside the current
# directory" -- i.e. apply nothing and still exit 0. Stop repo discovery at $K's parent so
# git apply behaves like GNU patch with $K as the root.
export GIT_CEILING_DIRECTORIES="$(cd "$K/.." && pwd)"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mapfile -t patches < <(ls "$SERIES" | grep -E '^[0-9]{4}-.*\.patch$' | sort)
[ "${#patches[@]}" -gt 0 ] || { echo "security patches: no patches in $SERIES" >&2; exit 2; }

# The series is generated against the pristine Tropsi-X Stock tree. Applying it on
# top of an already patched tree (e.g. a re-run without re-export) must fail loudly.
if grep -q "hlist_nulls_replace_init_rcu" include/linux/rculist_nulls.h 2>/dev/null \
   || grep -q "sk_nulls_replace_node_init_rcu" include/net/sock.h 2>/dev/null; then
  echo "security patches: tree already contains the series (re-export the pristine tree first)" >&2
  exit 1
fi

echo "security patches: applying ${#patches[@]} patches from LineageOS android_kernel_oneplus_sm8250"
n=0
for p in "${patches[@]}"; do
  n=$((n + 1))
  subj="$(sed -n 's/^Subject: \(\[PATCH[^]]*\] \)\{0,1\}//p' "$SERIES/$p" | head -1)"
  # --check first so a failure leaves the tree untouched; then apply for real.
  if ! err="$(git apply --check "$SERIES/$p" 2>&1)"; then
    echo "security patches: FAILED at $p ($subj)" >&2
    echo "$err" >&2
    exit 1
  fi
  git apply "$SERIES/$p"
done
# Prove the tree really changed: markers from late commits of the series (if git apply
# had silently applied nothing, these would be missing).
for m in "sk_nulls_replace_node_init_rcu:include/net/sock.h" \
         "hlist_nulls_replace_init_rcu:include/linux/rculist_nulls.h" \
         "reqsk_fastopen_remove(sk, req, false);:net/ipv4/tcp.c" \
         "READ_ONCE(sysctl_optmem_max):net/core/sock.c" \
         "pde_erase:fs/proc/generic.c"; do
  needle="${m%%:*}"; file="${m#*:}"
  grep -q -F "$needle" "$file" || { echo "security patches: series not applied ($file lacks '$needle')" >&2; exit 1; }
done
echo "security patches: all $n applied and verified"
