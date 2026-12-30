# OnePlus 9R (lemonades) kernel -- BakaSU + SUSFS

Reproducible kernel build for the **OnePlus 9R** running **OxygenOS 14.0.0.601**, with
**BakaSU** (KernelSU fork) and **SUSFS** baked in, de-branded so the kernel presents itself
exactly like the stock one.

The build is a single script chain that runs the same locally and on GitHub CI:

```
scripts/00_fetch.sh    # fetch inputs: pinned ones as-is, BakaSU + SUSFS backport at latest
scripts/01_hostdeps.sh # host packages (Ubuntu 24.04)
scripts/10_build.sh    # patch + compile + verify -> dist/boot_*.img, dist/AnyKernel3_*.zip
scripts/20_package.sh  # bundle the delivery zip (adds the manager APK + SUSFS module)
```

Most inputs are pinned in [`config/inputs.lock`](config/inputs.lock). Two **track upstream** and
are resolved to their newest version at fetch time: **BakaSU** (newest release) and the **SUSFS
4.19 backport** (newest NonGKI). Nothing heavy is committed except the SUSFS baseline snapshot in
`patches/` -- everything else is fetched.

## What it produces

| artifact | what it is |
|---|---|
| `dist/boot_*.img` | the stock boot image **repacked** around the new kernel: ramdisk / dtb / DTB-container / vbmeta / footer kept verbatim, only the kernel swapped, sections repositioned, footer offsets updated |
| `dist/AnyKernel3_*.zip` | the same kernel as an AnyKernel3 package (for TropsiFlasher / recovery) |
| `dist/BUILD_INFO.txt`, `SHA256SUMS` | build metadata + checksums |
| `dist/0001-kernel-changes.diff` | the full source delta vs the base tree, for review |

## The pieces

- **Base tree** -- Tropsi-X `Stock` @ `585d35ad52` (the source of release r1, the kernel this
  device is known to boot), de-branded. Pinned in the lock file; later commits touch vdso32 in
  a way this toolchain rejects.
- **Root** -- BakaSU, **tracks upstream** (newest release; kernel and manager come from the same
  release so their version codes stay matched). Baseline `v1.0.0` == KSU 35341. SUSFS
  **inline-hook** mode.
- **SUSFS** -- the 4.19 backport + a OnePlus/sm8250 fix, **tracked from the NonGKI repos** and
  synced into [`patches/`](patches/) at fetch time. `patches/` as committed is the baseline
  snapshot (v2.4.0); the build uses whatever NonGKI has latest.
- **Security backport series** -- 808 patches cherry-picked / hand-ported from LineageOS
  `android_kernel_oneplus_sm8250` (the OnePlus 8/9/9R lineage tree, which keeps receiving
  fixes after the stock tree stopped at 2024-05), applied right after the pristine export by
  [`scripts/apply_security_patches.sh`](scripts/apply_security_patches.sh). The series lives in
  [`patches/security/`](patches/security/) with a per-patch manifest
  ([`series.txt`](patches/security/series.txt): class, LineageOS commit, subject); every patch
  must apply with `git apply` -- no fuzz, hard failure otherwise. See
  [`patches/security/README.md`](patches/security/README.md) for scope, method and what was
  deliberately left out.
- **Baseband Guard** -- the anti-brick LSM from the base kernel, kept on.
- **Identity** -- `uname -r`, `/proc/version`, `uname -v` and `/proc/config.gz` are made
  **byte-identical to the stock OOS 14.0.0.601 kernel**. The values are read from the stock
  boot image, not guessed.
- **Hiding** -- `HIDE_KSU_SUSFS_SYMBOLS` (kallsyms carries no KSU/SUSFS symbols), plus SUSFS
  `SUS_PATH/MOUNT/KSTAT/MAP`, `OPEN_REDIRECT`, `SPOOF_UNAME`, `SPOOF_CMDLINE_OR_BOOTCONFIG`.

## Reproducibility

Two things had to be pinned to make repeated builds byte-identical:

1. **kheaders tar** -- `gen_kheaders.sh` tars the headers with cpio *copy* times, so every build
   would differ. `scripts/fix_kheaders_tar.py` (hooked into `gen_kheaders.sh`) rewrites every
   entry's mtime. By default all entries get a fixed `KHEADERS_EPOCH` -- fully self-contained.
   Set `KHEADERS_REF` to a past boot image to reproduce that artifact's exact tar mtimes instead.
2. **The pinned inputs** -- kernel commit, toolchain branch, BBG/AK3 commits, boot image sha256.

BakaSU and the SUSFS backport track upstream, so the build is reproducible *for a given pair of
upstream versions* (set `KSU_REF` and the NonGKI commits to freeze them), but two builds a month
apart can differ simply because upstream moved. Hold everything fixed and two consecutive builds
produce a byte-identical `boot_*.img`.

## The stock boot image

`inputs/boot.img` is the **only** input that cannot be regenerated from source: its ramdisk,
dtb, DTB-container, vbmeta and footer are OnePlus binaries. The build reads the stock identity
from it and repacks its sections around the new kernel.

- It comes from the **luk1337/oplus_archive** release for LE2101 (9R) OOS 14.0.0.601, hosted as
  a zstd asset `boot.img.zst` (~20.7 MB). `00_fetch.sh` downloads it, verifies its sha256, and
  decompresses it to `inputs/boot.img` (96 MiB).
- Both checksums are pinned in `config/inputs.lock`: `BOOT_IMG_URL`, `BOOT_IMG_ZST_SHA256`
  (the `.zst`) and `BOOT_IMG_SHA256` (the decompressed image).
- Hosting the compressed `.zst` (20.7 MB) keeps the artifact well under GitHub's 100 MB
  single-file ceiling, which the raw 96 MiB image would bump against.
- To use a local copy instead of downloading:
  `STOCK_BOOT_IMG=/path/to/boot.img bash scripts/10_build.sh`.

## Building

Locally:

```bash
bash scripts/00_fetch.sh     # set OP9R_PROXY_CONF=/path/to/p.conf if behind a proxy
bash scripts/01_hostdeps.sh
bash scripts/10_build.sh     # -> dist/
bash scripts/20_package.sh   # -> package/*.zip
```

On GitHub: [`.github/workflows/release.yml`](.github/workflows/release.yml) runs **monthly**
(1st, 03:00 UTC) and on manual dispatch. It fetches (tracking BakaSU + NonGKI), builds, packages,
then cuts a release: **draft -> attest -> publish**. If the build fails -- the tracked versions no
longer pair up -- no release is cut; the failure is the signal. The pinned heavy inputs (toolchain,
kernel tree, ccache) are cached between runs; the tracked ones are re-fetched every time.

Useful overrides (env beats the lock file):

```bash
KSU_REF=main bash scripts/10_build.sh        # track BakaSU main instead of the pinned tag
ENABLE_BBG=0 bash scripts/10_build.sh        # drop Baseband Guard
JOBS=8 bash scripts/10_build.sh
```

`scripts/dryrun.sh` runs the patch/hook/Kconfig checks **without** compiling -- handy after
touching the SUSFS patches or the defconfig.

## Layout

```
config/inputs.lock             pinned inputs + the tracking knobs (source this)
patches/                       SUSFS 4.19 backport baseline (refreshed from NonGKI at fetch time)
patches/security/              LineageOS security backport series (808 patches + series.txt manifest)
scripts/                       the build chain + helpers (resolve_bakasu_latest.py, bootimg_repack.py, ...)
.github/workflows/release.yml  monthly build + draft/attest/publish release
README.md / NOTES.md
# fetched at build time (gitignored): kernel/ toolchain/ ksu/ misc/ ak3/ inputs/ archives/
#   upstream/ build/ dist/ package/ ccache/ SOURCES.txt .resolved.env
```
