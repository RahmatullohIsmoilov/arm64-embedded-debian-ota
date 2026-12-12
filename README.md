# arm64-embedded-debian-ota

[![ci-qemu-test](https://github.com/RahmatullohIsmoilov/arm64-embedded-debian-ota/actions/workflows/ci-qemu-test.yml/badge.svg)](https://github.com/RahmatullohIsmoilov/arm64-embedded-debian-ota/actions/workflows/ci-qemu-test.yml)

An ARM64 embedded Linux system built from source, with A/B over-the-air updates
that roll back automatically when an update fails to boot. Everything runs on
QEMU's `virt` board, and every claim below is checked by a test whose serial
log is committed in this repository.

## Overview

**What it is.** A device software stack of the kind used in routers, gateways
and industrial controllers:

- a **bootloader** (U-Boot) and a **Linux kernel** built for 64-bit ARM;
- a **Debian** operating system image built by a reproducible recipe, with two
  copies of the system ("slot A" and "slot B");
- **signed over-the-air updates** (RAUC) that install into the inactive slot.
  If the new version doesn't start cleanly 3 times in a row, the device
  switches back to the previous version on its own;
- **continuous integration** (GitHub Actions) that builds it all from scratch
  and boots it in an emulator on every push.

**Technologies:** U-Boot · Linux kernel 6.18 LTS · ARM64 / AArch64 · BSP and
Kconfig · Debian 13 · debos · RAUC · A/B OTA updates · automatic rollback ·
dm-verity · X.509 code signing · systemd · device tree · QEMU ·
GitHub Actions · Make · Bash · Expect

**What is proven, and where:**

| Claim | Evidence |
|---|---|
| U-Boot boots a custom kernel and keeps settings across power cycles | [`01-…/logs/env-persistence.log`](01-uboot-kernel-bsp/logs/env-persistence.log) |
| Debian boots from slot A; Linux and U-Boot read each other's settings | [`02-…/logs/test-image.log`](02-debos-ab-image/logs/test-image.log) |
| A signed update moves the device from A to B | [`03-…/logs/ota-serial.log`](03-rauc-ota-rollback/logs/ota-serial.log), phases 1–3 |
| A broken update rolls back by itself after 3 failed boots | [`03-…/logs/rollback-proof.log`](03-rauc-ota-rollback/logs/rollback-proof.log) |
| Everything builds and passes from a fresh clone | the CI badge above; each run's summary page shows the rollback log |

## How it works

### Boot flow

```
 power on
    │
    ▼
 pflash0 ── U-Boot 2026.10 ──────────────── pflash1: environment (256 KiB @ 0x04000000)
    │      reads BOOT_ORDER / BOOT_A_LEFT / BOOT_B_LEFT ◄──────────┐
    ▼                                                              │ fw_setenv
 boot.scr (vfat partition 1)                                       │ (rauc install,
    │  first slot in BOOT_ORDER with attempts left;                │  rauc mark-good)
    │  attempts -= 1; saveenv; then boot it                        │
    ▼                                                              │
 /boot/Image from rootfs_a or rootfs_b (ext4) ── Linux 6.18 LTS    │
    │  root=PARTLABEL=rootfs_x  rauc.slot=x  panic=5               │
    ▼                                                              │
 systemd ── multi-user.target ── ota-health-check ── rauc status mark-good
                                      │ unhealthy
                                      └── reboot (attempt counted)
```

### Disk layout (GPT, 3.7 GiB sparse image)

```
 ┌─ p1 boot ────┬─ p2 rootfs_a ──────┬─ p3 rootfs_b ──────┬─ p4 data ─────┐
 │ vfat 128 MiB │ ext4 1.5 GiB       │ ext4 1.5 GiB       │ ext4 512 MiB  │
 │ boot.scr     │ Debian 13 +        │ written by the     │ /data: RAUC   │
 │ (slot logic) │ /boot/Image        │ next update        │ status, logs; │
 │              │                    │                    │ kept on OTA   │
 └──────────────┴────────────────────┴────────────────────┴───────────────┘
```

Each kernel lives inside its slot, so an update replaces kernel and root
filesystem together, and a rollback restores both.

### Update and rollback

```
 rauc install update.raucb
   verify CMS signature against /etc/rauc/ca.cert.pem
   mount payload through dm-verity, write ext4 image to the inactive slot
   BOOT_ORDER="B A", BOOT_B_LEFT=3                 ─► reboot
 U-Boot: B has attempts → BOOT_B_LEFT=2, boot B
   healthy?  yes → rauc status mark-good → BOOT_B_LEFT=3        (committed)
             no  → panic / failed unit / watchdog → reboot
                   ... BOOT_B_LEFT reaches 0 → U-Boot skips B → boots A (rolled back)
```

## Repository layout

| Directory | Contents | Details |
|---|---|---|
| [`01-uboot-kernel-bsp/`](01-uboot-kernel-bsp/) | U-Boot and kernel configs, boot script, initramfs, boot/env tests | [README](01-uboot-kernel-bsp/README.md) |
| [`02-debos-ab-image/`](02-debos-ab-image/) | debos recipe, A/B partitioning, `fw_env.config`, image test | [README](02-debos-ab-image/README.md) |
| [`03-rauc-ota-rollback/`](03-rauc-ota-rollback/) | RAUC config, boot-counter script, keys, bundles, OTA test | [README](03-rauc-ota-rollback/README.md) |
| [`04-ci-qemu-validation/`](04-ci-qemu-validation/) | lint checks, 90 s headless boot smoke test | [Makefile](04-ci-qemu-validation/Makefile) |
| [`.github/workflows/`](.github/workflows/ci-qemu-test.yml) | CI: build everything, run all tests, publish the rollback log | |
| [`Makefile`](Makefile) | `make test-stage1` … `test-stage4`, or `make test` for all | |

## Reproduce it

Requirements: Ubuntu 24.04 x86_64 (a VM is fine), 4 GB RAM plus swap,
about 25 GB free disk, `sudo`. No ARM hardware needed. The CI workflow runs these same
targets on a fresh clone:

```bash
git clone https://github.com/RahmatullohIsmoilov/arm64-embedded-debian-ota.git
cd arm64-embedded-debian-ota
make deps          # cross toolchain, QEMU, debos, ARM64 emulation, RAUC, shellcheck

make test          # everything, in order: lint, stage 1, stage 2, smoke, stage 3
```

Or one stage at a time (each builds whatever it needs from earlier stages):

| Command | Tests | Time (2-core host) |
|---|---|---|
| `make test-stage1` | U-Boot + kernel: boot chain to userspace; env persistence and bootcount across cold restarts | ~10 min incl. build |
| `make test-stage2` | Debian A/B image: slot A boot, mounts, systemd state, SSH, U-Boot ↔ Linux env | ~12 min incl. image build |
| `make test-stage3` | RAUC: update A→B, broken update and unhealthy update both roll back | ~22 min incl. image build |
| `make test-stage4` | lint (scripts, boot scripts, debos dry-run, Kconfig) + boot to login within 90 s | ~2 min once the image exists |

In a small VM, give the boot smoke test more time: `make test SMOKE_TIMEOUT=300`.
To explore by hand: `make -C 03-rauc-ota-rollback run` (log in as `root` / `root`), then
`mount /dev/disk/by-label/updates /mnt && rauc install /mnt/update-v2.raucb && reboot`.

## Real outputs

From test runs on a VirtualBox VM (Ubuntu 24.04, 2 vCPU, 4 GB). Full logs are
linked; nothing below is edited except where marked.

**Partition table of the built image** (`sfdisk -l`, printed by `make image`; path shortened):

```
Disk debian-arm64-ab.img: 3.63 GiB, 3894411264 bytes, 7606272 sectors
Disklabel type: gpt

Device                  Start     End Sectors  Size Type
debian-arm64-ab.img1     2048  264191  262144  128M Microsoft basic data
debian-arm64-ab.img2   264192 3409919 3145728  1.5G Linux filesystem
debian-arm64-ab.img3  3409920 6555647 3145728  1.5G Linux filesystem
debian-arm64-ab.img4  6555648 7604223 1048576  512M Linux filesystem
```

**`rauc status` after installing update v2.0.0** (device now running slot B;
[`ota-serial.log`](03-rauc-ota-rollback/logs/ota-serial.log), phase 3):

```
=== System Info ===
Compatible:  arm64-embedded-debian-ota/qemu-virt
Variant:
Booted from: rootfs.1 (B)

=== Bootloader ===
Activated: rootfs.1 (B)

=== Slot States ===
x [rootfs.1] (/dev/disk/by-partlabel/rootfs_b, ext4, booted)
      bootname: B
      boot status: good

o [rootfs.0] (/dev/disk/by-partlabel/rootfs_a, ext4, inactive)
      bootname: A
      boot status: good
```

**U-Boot rolling back from a broken update**
([`rollback-proof.log`](03-rauc-ota-rollback/logs/rollback-proof.log), phase 5;
attempts 1 and 2 and some test-check lines omitted; attempts 1 and 2 are
identical apart from the counter):

```
== RAUC: BOOT_ORDER=[A B] BOOT_A_LEFT=3 BOOT_B_LEFT=3 ==
== RAUC: booting slot A, 2 attempts left after this one ==
   ...
== RAUC: BOOT_ORDER=[A B] BOOT_A_LEFT=1 BOOT_B_LEFT=3 ==
== RAUC: booting slot A, 0 attempts left after this one ==
Kernel command line: console=ttyAMA0,115200 earlycon=pl011,0x9000000 root=PARTLABEL=rootfs_a rootfstype=ext4 rootwait rw panic=5 rauc.slot=A
OTA-DEMO: this update ships a broken /sbin/init; exiting so the kernel panics
Kernel panic - not syncing: Attempted to kill init! exitcode=0x00000100
Rebooting in 5 seconds..
== RAUC: BOOT_ORDER=[A B] BOOT_A_LEFT=0 BOOT_B_LEFT=3 ==
== RAUC: slot A has no attempts left, skipping it ==
== RAUC: booting slot B, 2 attempts left after this one ==
Kernel command line: console=ttyAMA0,115200 earlycon=pl011,0x9000000 root=PARTLABEL=rootfs_b rootfstype=ext4 rootwait rw panic=5 rauc.slot=B
ota-health-check[150]: ota-health-check: healthy (slot B)
ok   rolled back: running v2.0.0 again
ok   slot B: committed (BOOT_B_LEFT reset to 3)
ok   slot A stays marked bad (BOOT_A_LEFT=0)
ok   rauc status reports slot A bad
```

**Linux and U-Boot sharing settings**
([`test-image.log`](02-debos-ab-image/logs/test-image.log)): U-Boot saved
`uboot_marker` and Linux read it; Linux wrote `linux_marker` and U-Boot read it
after a cold restart:

```
uboot_marker=from-uboot-1797014772-35611
ok   U-Boot -> Linux: fw_printenv sees uboot_marker
linux_marker=from-linux-1797014772-35611
ok   Linux -> flash: fw_setenv writes linux_marker
ok   Linux -> U-Boot: U-Boot reads linux_marker after a cold restart
PASS: Debian boots from slot A; Linux <-> U-Boot env round trip works
```

## Measurements

| | 2-core cloud host | VirtualBox VM (2 vCPU, 4 GB) |
|---|---|---|
| Minimal kernel build (6.18, `JOBS=2`) | 6 min 33 s | about 10 min |
| Debian image build (debos, no KVM) | about 9 min | about 15 min |
| Power-on to login prompt | 52 s | — |
| `saveenv` (256 KiB, emulated flash) | 28 s (61 s before the CFI fix) | minutes |
| Bundle size / build time | 80 MB each / 50 s for three | — |
| `make test-all` (Stage 3) | 10 min 44 s | not timed; several times slower |

## Problems solved along the way

Each one is written up in the stage READMEs, with the error message, the cause and the fix:

| Problem | Cause | Fix |
|---|---|---|
| `saveenv` timed out | U-Boot ignored the device tree's `bank-width` and guessed a 16-bit flash bus; QEMU bug #2343 breaks buffered writes | probe from 32-bit width; word writes ([Stage 1](01-uboot-kernel-bsp/README.md)) |
| `fw_setenv` on a new device could stop it booting | blank env: the first write would contain only RAUC's variables, no `bootcmd` | ship U-Boot's default env as `/etc/u-boot-initial-env` ([Stage 2](02-debos-ab-image/README.md)) |
| no login prompt, 90 s device timeouts | `udev` isn't in Debian `minbase` | install it explicitly ([Stage 2](02-debos-ab-image/README.md)) |
| update rejected: *certificate is not yet valid* | kernel never set the clock from the RTC (`RTC_HCTOSYS` off) | enable it; test checks the date ([Stage 3](03-rauc-ota-rollback/README.md)) |
| *Unexpected dm-verity status 'V -'* | Linux ≥ 6.19 changed the format; Debian 13's RAUC 1.13 predates the fix | move to Linux 6.18 LTS ([Stage 1](01-uboot-kernel-bsp/README.md)) |
| bundle mount: *Invalid argument* | squashfs gzip vs a kernel with only XZ/ZSTD | bundles built with zstd ([Stage 3](03-rauc-ota-rollback/README.md)) |

## Limitations

This is a development setup, and parts of it would change for a product:

- **Development credentials.** The root password is `root`, SSH allows
  password login, and the signing keys are generated locally. A product ships
  key-only SSH and signs releases with a CA key kept offline or in an HSM.
- **No secure boot.** U-Boot doesn't verify the kernel. RAUC verifies bundles,
  but a full chain of trust would add FIT image signatures and a verified
  U-Boot.
- **QEMU only.** Porting to a real board (e.g. an i.MX8 or a Raspberry Pi 4)
  means a board defconfig, a device tree, and env storage on eMMC/SPI flash;
  the RAUC and image layers carry over.
- **Slow env writes under emulation.** Every boot saves the env (about 30 s in
  QEMU 8.2, near-instant on real flash or QEMU ≥ 9.0.1).
