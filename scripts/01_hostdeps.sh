#!/usr/bin/env bash
# 01_hostdeps.sh -- host build dependencies for a 4.19 kernel (Ubuntu 24.04).
# On GitHub CI this runs with direct egress. Locally behind a proxy, set
# OP9R_PROXY_CONF to a proxychains config file.
set -uo pipefail
if [ -n "${OP9R_PROXY_CONF:-}" ]; then PC=(proxychains4 -q -f "$OP9R_PROXY_CONF"); else PC=(); fi
export DEBIAN_FRONTEND=noninteractive
sudo "${PC[@]}" apt-get update -qq
sudo "${PC[@]}" apt-get install -y --no-install-recommends \
  bison flex libssl-dev libelf-dev zlib1g-dev libncurses-dev liblz4-tool \
  ccache libdw-dev rsync cpio python3 p7zip-full zip file xz-utils lzma zstd
echo "hostdeps rc=$?"
