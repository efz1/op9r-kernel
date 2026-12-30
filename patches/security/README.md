# LineageOS security backport series (OnePlus 9R, Tropsi-X Stock 4.19.157)

The stock OxygenOS 14 kernel tree stopped receiving security fixes in **May 2024**.
LineageOS maintains the same sm8250 hardware in `android_kernel_oneplus_sm8250` and
keeps backporting fixes (many of them 2024-2026 local-privesc / use-after-free /
out-of-bounds bugs). This directory carries those fixes onto the stock tree.

```
patches/security/NNNN-<subject>.patch   git format-patch output, applied in numeric order
patches/security/series.txt             manifest: patch, class, origin (cherry-pick / hand-port),
                                        LineageOS commit, subject
scripts/apply_security_patches.sh       applies the series to the exported tree (git apply, strict)
```

## How the series was built

* Source of truth: the `security` branch (base = Tropsi-X Stock `585d35ad52`, the tree in
  `config/inputs.lock`). `git format-patch <base>..security` produced these files, so the
  series applies with `git apply` (no fuzz, no 3-way merge, no offsets).
* Every LineageOS commit in the security window was classified by subject/body (use-after-free,
  OOB, UAF, refcount, race, CVE, syzbot, ...). The HIGH/MED/LOW class is recorded per patch in
  `series.txt`.
* Commits that applied cleanly were cherry-picked as-is (trailer
  `[op9r-kernel: cherry-picked from LineageOS ... commit <sha>]`).
* Commits that conflicted were hand-ported to the 4.19 code structure and marked
  `[op9r-kernel: hand-port of LineageOS ... commit <sha>]`; the commit body says what was adapted.
* Commit messages are ASCII-only (non-ASCII names/symbols were folded, e.g. e.g. "Blaese" for a name with an umlaut,
  arrows -> `->`); no non-English text is added to the code or comments.
* Commits that touch code this tree does not have (BPF links / sk_lookup helpers / flow dissector
  BPF, clone3 + `set_tid`, lockdown LSM, `skb_clone_and_charge_r`, kTLS, seg6, OSS emulation,
  NFC, geneve, the 5.x+ ipv6 `fib6_nh` / nexthop code, the 5.x+ jbd2/psqi structure, ...) were
  skipped as not applicable; same for refactors with no security effect.

## What the series covers (highlights)

* **Memory / core**: memcg pcpu refcount UAF, slab/slub fixes, `userfaultfd`, `mmap`, vma,
  `proc_readdir` UAF (`pde_erase`), `cgroup` css locking, futex robust-list exit race,
  kprobes module UAF, writeback/cgroup umount race, sysctl data races.
* **Filesystems (what the device mounts)**: ext4 (xattr inode refcount, split extent UAF,
  on-line resize, corrupted bitmaps), f2fs (sysfs OOB, whiteout dentry, `evict_inode` panic,
  sanity checks), fuse (deadlocks, `LLONG_MAX` overflow, bad inode), incfs, plus jbd2.
* **Networking**: TCP (fastopen `fastopen_rsk` UAF, ehash insert race, urgent-data retransmit,
  syncookie races, `inet_ehash_insert`), ipv4/ipv6 (uninit `__ip_make_skb`, `tcp_v6_do_rcv`
  listener race, icmp NAT direction), netfilter (nf_queue bridge `skb->dev` UAF, lwtunnel),
  packet/bridge/unix poll + GC races, CDC-NCM overflow, ppp LCP, rmnet `skb->dev`, qrtr overflow,
  bluetooth (MGMT TLV OOB), netdev core (`skb_assert_len`, bridge xmit header).
***Drivers / subsystems on this device**: adsprpc `put_args` UAF (DSP), gic-v3-its double free,
  remoteproc crash-vs-delete race, firmware loader sysfs fallback, evdev info leak, usbnet,
  loop device overflow, schedutil, CDC-NCM, f_ncm gadget datagram bounds and mmc.

## Deliberately NOT in the series (documented, revisit later)

| Item | Why not |
|---|---|
| Reverts of the android speculative-page-fault code (2019-2024 android-common housekeeping) | not a security fix; the vendor `mm/memory.c` relies on SPF (`CONFIG_SPECULATIVE_PAGE_FAULT=y`); removing it is a separate project |
| `arm64: errata: Mitigate TLBI errata` (CVE-2025-10263, Cortex-A77/X1 class cores) | mitigation keys on Arm MIDRs; SM8250 uses Qualcomm custom cores (Kryo 585/695) whose erratum status is unpublished -- needs a Qualcomm erratum statement first |
| `lib/lzo` safe compression interface (crypto/lzo output overrun) | 4.19 has the non-RLE compressor, this is a full rewrite; every in-tree 4.19 user (zram, zswap, f2fs) allocates worst-case buffers and there is no unprivileged `AF_ALG` compress path |
| `usb: xhci` slot_id race (2eb03376151b) | 4.19 frees the virt device in the disable-slot completion handler under `xhci->lock`, so the 6.x race does not exist here |
| `devcoredump` lockdep circular lock | lockdep-only, depends on the 6.x `devcd->mutex` design |
| BPF verifier / cgroup BPF / test_run fixes | unprivileged BPF is disabled by Android init (`kernel.unprivileged_bpf_disabled`); `CONFIG_USER_NS` is off, so `CAP_BPF`/`CAP_NET_ADMIN` paths are root-only. Cheap clean ones may be added later |
| `CONFIG_USER_NS`-only attack surface (nf_tables, xt_u32, netem, sch_api) | root-only on this kernel |

## Applying / testing

```
scripts/apply_security_patches.sh <exported-kernel-tree>   # what 10_build.sh runs at step 1b
SKIP_SECURITY_PATCHES=1 scripts/10_build.sh                # build without the series (not advised)
```

`series.txt` is regenerated from the `security` branch, not edited by hand; to refresh the
series, cherry-pick new LineageOS commits onto that branch and re-run `git format-patch`.
