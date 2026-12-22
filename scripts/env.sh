# env.sh -- source me for the same build environment as 10_build.sh (manual debugging).
#   . scripts/env.sh
#   mk fs/exec.o
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
. "$W/config/inputs.lock"
export PATH="$W/toolchain/aosp-clang-src/clang-r416183b/bin:$W/toolchain/aarch64-linux-android-4.9/bin:$W/toolchain/arm-linux-androideabi-4.9/bin:$PATH"
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-android- CROSS_COMPILE_COMPAT=arm-linux-androideabi- CLANG_TRIPLE=aarch64-linux-gnu-
export KBUILD_BUILD_USER=root KBUILD_BUILD_HOST=dg02-pool06-kvm75 KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP="Thu Jun 6 14:53:14 CST 2024"
export KBUILD_COMPILER_STRING="clang version 10.0.7 for Android NDK, GNU ld (binutils-2.27-bd24d23f) 2.27.0.20170315"
export CCACHE_DIR="$W/ccache" CCACHE_MAXSIZE=12G CCACHE_NOHASHDIR=true
export K="$W/build/kernel" OUT="$W/build/out"
mk() { make -C "$K" O="$OUT" CC="ccache clang" LD_COMPAT=arm-linux-androideabi-ld.bfd "$@"; }
