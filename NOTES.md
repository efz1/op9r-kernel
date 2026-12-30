# NOTES -- decisions and gotchas behind this build

A condensed record of the non-obvious choices. The "why" behind each line of `10_build.sh`.

## Base tree

- **Tropsi-X `Stock` @ `585d35ad52`**, not the branch tip. The tip adds a vdso32 change
  (integrated assembler) that this toolchain rejects; `585d35ad52` is the 2026-11-15 tip ==
  the source of release r1, the kernel the device is known to boot.
- The tree is Tropsi's, so it carries Tropsi's fixes (qcacld built-in, dtc v1.5.1, `-z norelro`,
  vdso32 tweaks, warning cleanups) and its thermal/GPU tuning. Those are kept; the branding is
  removed (`NAME`, `KBUILD_BUILD_USER/HOST`, `CONFIG_LOCALVERSION`, AK3 `kernel.string`).

## Root / SUSFS

- **BakaSU** (KernelSU fork) pinned to `v1.0.0` == KSU **35341** == the manager APK's version
  code. `kernel/Kbuild` computes `30000 + <commit count> + 700`; keeping the kernel and the
  manager on the same commit is what stops the manager from "falling behind".
- Hook mode is **SUSFS inline** (`CONFIG_KSU=y` + `CONFIG_KSU_SUSFS=y`), not tracepoint (GKI2
  only) and not manual. BakaSU's `tools/inline_hook_check.mk` requires 8 hooks; `10_build.sh`
  verifies all 8 are present and that no incompatible old-style hook names remain.
- **Order matters**: `clean_hook.sh` removes `drivers/kernelsu`, so it runs *before* the BakaSU
  wiring, then the SUSFS backport, then the inline hooks. (Getting this order wrong once made a
  hook silently skip.)
- The SUSFS 4.19 backport is **v2.4.0** (same as the 5.10 mainline), from NonGKI_Kernel_Build_2nd,
  plus the OnePlus/sm8250 fix (`fs/namespace.c`, `fs/notify/fdinfo.c`) from NonGKI_Kernel_Patches.
  Both are **vendored in `patches/`** so the build doesn't depend on those repos staying put.

## Symbol hiding

- The backport hides KSU/SUSFS symbols from kallsyms with a **fixed list of 570 names** -- anything
  BakaSU adds later leaks through. `scripts/patch_kallsyms_hide.py` adds a **generic rule**: hide a
  symbol if `ksu` / `ksud` / `kernelsu` / `bakasu` / `susfs` appears as a stand-alone name token
  (delimited by non-alphanumerics). `checksum` / `cksum` never match (no token boundary).
  This hid 84 extra symbols. `scripts/kallsyms_check.py` decodes the kallsyms table out of the
  built `vmlinux` and fails the build if anything matches.
- BakaSU only resolves *kernel* symbols through kallsyms at run time (never its own), so hiding
  its own symbols is safe.

## Identity (making it look stock)

- `uname -r` = `4.19.157-perf+`. The base tree had deleted the `+` logic from
  `scripts/setlocalversion`; `fix_setlocalversion.py` restores it and a `.scmversion` file
  containing `+` supplies the suffix.
- `/proc/version` and `uname -v`: `KBUILD_BUILD_USER=root`, `KBUILD_BUILD_HOST=dg02-pool06-kvm75`,
  `KBUILD_BUILD_TIMESTAMP="Thu Jun 6 14:53:14 CST 2024"`, and a `KBUILD_COMPILER_STRING` hook added
  to `scripts/mkcompile_h` so the compiler line reads `clang version 10.0.7 for Android NDK, GNU ld
  (binutils-2.27-...)` -- verbatim from the stock boot image.
- `/proc/config.gz`: the payload is replaced with the config extracted from the stock kernel
  (`extract-ikconfig`), so it is byte-identical to stock (no `CONFIG_KSU` visible).
- All of these are **verified against the stock boot image** at build time, not assumed.

## boot.img repack

- A boot image is a **sequential layout**: `[header][kernel][ramdisk][second][dtb]` then the OEM
  DTB-container, then the AVB vbmeta + footer. Shrinking the kernel (47.5 MB raw -> 21.8 MB gzip)
  moves every following section up. An earlier in-place kernel swap left the ramdisk/dtb at their
  stock positions with ~25 MB of zeros where the loader expected them -- it worked by luck at best.
- `scripts/bootimg_repack.py` re-packs compactly: kernel -> ramdisk -> dtb -> container (verbatim,
  right after the dtb) -> vbmeta (verbatim) -> footer with updated `original_image_size` /
  `vbmeta_offset`. Total file size is kept identical to stock.
- The stock image carries an **undocumented ~11 MB DTB container** after the declared sections
  (21 FDTs + a record region); a magiskboot repack would drop it. The repack keeps it verbatim.
- The kernel in the boot image is `Image.gz` (the raw Image, 56 MB, no longer fits the old slot
  and gzip is what the device already ran).

## Reproducibility

- **kheaders tar**: `gen_kheaders.sh` copies headers with cpio, whose copy time lands in the tar,
  so every build differed -> different `kheaders.o` -> different link layout -> different Image.
  `fix_kheaders_tar.py` (hooked into `gen_kheaders.sh`) rewrites every entry's mtime. Default:
  a fixed `KHEADERS_EPOCH` (self-contained). Optional `KHEADERS_REF`: reproduce a past artifact.
  The GNU-tar checksum is recomputed as the sum of all 512 header bytes with the chksum field
  (bytes 148..155) treated as 8 spaces.
- With that, consecutive builds are byte-identical.

## Toolchain

- clang **r416183b** (AOSP `android12L-release`), GCC 4.9 binutils for the 32-bit compat side.
- **vdso32 is linked with `ld.bfd`**: the AOSP default (gold) produces an ELF layout that the same
  binutils' `objcopy -S` rejects ("Not enough room for program headers"). Functionally identical.

## What this does *not* hide

Kernel-level traces only. The unlocked bootloader state and hardware key attestation are not the
kernel's business; run-time mount/file traces are handled by SUSFS + the manager's per-app unmount
config. See the delivery README for the post-flash self-check.

## Version coupling and upstream tracking

The build tracks two upstreams: **BakaSU** (newest release) and the **NonGKI SUSFS 4.19 backport**
(newest). They are not independent -- an experiment across versions showed they must move as a
compatible pair:

| BakaSU | SUSFS | result |
|---|---|---|
| v1.0.0 (35341) | v2.3.0 | **compile fails** -- BakaSU's kernel code calls SUSFS functions v2.3.0 lacks (`susfs_parse_sus_path_app_strings`, `CMD_SUSFS_SET_SUS_PATH_UID_FILTER`, `susfs_set_sus_path_uid_filter`) |
| v1.0.0 (35341) | v2.4.0 | builds; boot.img byte-identical to the reference |
| main (35348)   | v2.4.0 | builds |

Two things moved between SUSFS v2.3.0 and v2.4.0:

1. **The symbol-hiding mechanism relocated.** v2.3.0 hides at *runtime* (`kernel/kallsyms.c`, an
   `s_show()` prefix filter); v2.4.0 hides at *build time* (`scripts/kallsyms.c`, a fixed name list
   plus our generic token rule). `patch_kallsyms_hide.py` anchors on the v2.4.0 location and skips
   gracefully when the build-time list is absent.
2. **BakaSU outgrew the older SUSFS.** Its kernel code uses functions introduced in v2.4.0, so an
   older SUSFS no longer satisfies it.

Upshot for the monthly release: BakaSU sets a floor on SUSFS (it needs at least the version whose
API BakaSU calls), and the two should stay a matched pair. The build fails loudly at compile time
when they do not -- that failure is the signal, which is why there is no separate pre-check. Pin
`KSU_REF` and the NonGKI commits in `config/inputs.lock` to freeze a known-good pairing.

## Security backport series (patches/security)

The stock tree's last security fixes are from May 2024. `patches/security/` carries 808
patches from LineageOS `android_kernel_oneplus_sm8250` (same SoC/family, still maintained) --
578 of them in the HIGH relevance class (UAF/OOB/refcount/race fixes from 2024-2026), the rest
medium/low fixes and the prerequisites they need. The series is applied right after the pristine
export (step 1b of `10_build.sh`, `scripts/apply_security_patches.sh`) with strict `git apply`;
the manifest `patches/security/series.txt` lists class + LineageOS commit for every patch.

Method and the list of things deliberately left out (SPF reverts, the Cortex-A77/X1 TLBI erratum
CVE-2025-10263 whose applicability to Qualcomm's custom cores is unconfirmed, lzo safe compress,
BPF verifier work behind the Android unprivileged-BPF ban) are in `patches/security/README.md`.
The SUSFS patch still applies on the patched tree with only the two known rejects
(`fs/namespace.c`, `fs/notify/fdinfo.c`) that `patches/susfs_fixed.patch` repairs, so the
build flow is unchanged.
