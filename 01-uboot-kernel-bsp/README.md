# Stage 1: ARM64 boot chain on QEMU (U-Boot → boot.scr → Linux)

Mainline **U-Boot v2026.10** and **Linux 6.18 LTS (v6.18.67)**, cross-compiled for
`qemu-system-aarch64 -machine virt`. U-Boot runs from emulated NOR flash, keeps
its environment and boot counter in a second flash bank that survives power
cycles, sources a `boot.scr` from a GPT disk, and boots the kernel into a tiny
initramfs that reports what it sees and powers the VM off.

```
 pflash0 (64 MiB, read-only)   pflash1 (64 MiB)            virtio-blk disk (GPT)
 ┌──────────────┐              ┌──────────────────┐        ┌─ p1 FAT32 "BOOT" ───────┐
 │ u-boot.bin   │──reset──▶    │ env @ 0x04000000 │        │ boot.scr                │
 │ @ 0x00000000 │  U-Boot ────▶│ bootcount,       │        │ Image (Linux 6.18 LTS)  │
 └──────────────┘   │          │ upgrade_available│        │ initramfs.cpio.gz       │
                    │          └──────────────────┘        └─────────────────────────┘
                    └─ bootcmd: load virtio 0:1 boot.scr ─▶ booti Image initrd fdt ─▶ /init
```

## Quick start (Ubuntu 22.04/24.04 x86_64)

```bash
make deps        # cross toolchain, QEMU, mkimage, mtools, expect (sudo)
make all         # clone sources, build U-Boot + kernel + initramfs + disk + flash
make run         # interactive; press a key at the countdown for the U-Boot shell
                 # Ctrl-A X quits QEMU, Ctrl-A C toggles the QEMU monitor
make test        # headless: full boot chain + env/bootcount persistence
```

Pin other versions with `make UBOOT_VERSION=v2026.07 LINUX_VERSION=v6.18.60` (see [Kernel version](#kernel-version) before going past 6.18).

The kernel config is chosen with `KCONFIG` (see [Kernel configuration](#kernel-configuration)):

```bash
make all                     # KCONFIG=minimal (default): ~7 min kernel build on 2 cores
make all KCONFIG=defconfig   # arm64 defconfig + OTA options: ~32 min on 2 cores
```

Each kernel version and config builds into its own `out/linux-<version>-<KCONFIG>/`,
so switching back and forth never rebuilds the other. The result is published
as `out/Image-<KCONFIG>` (that's what Stage 2 picks up), and the boot disk is
`out/boot-<KCONFIG>.img`.

| Target | Output |
|---|---|
| `make uboot` | `out/u-boot/u-boot.bin` (config checked against the fragment) and `out/u-boot/u-boot-initial-env` (default env as text, installed into Linux by Stage 2) |
| `make kernel` | `out/Image-<KCONFIG>`, built in `out/linux-<version>-<KCONFIG>/` (config checked against the fragments) |
| `make initramfs` | `out/initramfs.cpio.gz`: static `/init`, no busybox |
| `make bootscr` | `out/boot.scr` from `boot.cmd` |
| `make bootimg` | `out/boot-<KCONFIG>.img`: GPT + FAT32 partition, built without root |
| `make flash` | `out/flash0.img` (U-Boot), `out/flash1.img` (env, created once) |
| `make reset-env` | wipes `flash1.img` back to erased NOR (0xFF) |

## Layout

```
01-uboot-kernel-bsp/
├── Makefile                         # every step, out-of-tree builds into out/
├── boot.cmd                         # U-Boot script source -> out/boot.scr
├── configs/
│   ├── uboot-qemu-ota.fragment          # merged onto qemu_arm64_defconfig
│   ├── linux-qemu-virt-minimal.fragment # KCONFIG=minimal: the QEMU virt board
│   └── linux-qemu-ota.fragment          # both configs: OTA/RAUC requirements
├── initramfs/{init.c,initramfs.list}
├── scripts/
│   ├── verify-config.sh             # fails if Kconfig silently dropped an option
│   ├── test-boot.sh                 # ordered milestone check of the serial log
│   └── test-env.exp                 # 3 cold boots: saveenv, count, read back
└── logs/                            # serial captures from real runs:
                                     #   boot-serial-minimal.log, boot-serial-defconfig.log,
                                     #   env-persistence.log
```

## QEMU command line, flag by flag

```bash
qemu-system-aarch64 \
  -machine virt,secure=off,virtualization=off \
  -cpu cortex-a57 -smp 2 -m 1024 \
  -drive if=pflash,format=raw,index=0,readonly=on,file=out/flash0.img \
  -drive if=pflash,format=raw,index=1,file=out/flash1.img \
  -drive if=none,format=raw,id=disk0,file=out/boot-minimal.img \
  -device virtio-blk-device,drive=disk0 \
  -netdev user,id=net0 -device virtio-net-device,netdev=net0 \
  -nographic
```

| Flag | What it does |
|---|---|
| `-machine virt` | QEMU's generic paravirtual Arm board. QEMU generates a device tree for it and places it at the start of RAM (`0x40000000`). |
| `secure=off` | No EL3/TrustZone, so no TF-A is needed. U-Boot is the first code to run. |
| `virtualization=off` | No EL2. The CPU starts at EL1, where both U-Boot and Linux run. |
| `-cpu cortex-a57` | An explicit 64-bit core. Without it `virt` defaults to a 32-bit CPU. |
| `-smp 2 -m 1024` | 2 cores and 1 GiB of RAM, described to U-Boot and Linux through the generated DT. |
| `if=pflash,index=0` | Flash bank 0 at `0x00000000`, where the CPU fetches its first instruction. Holds `u-boot.bin`. `readonly=on` write-protects it the way real boot flash usually is. |
| `if=pflash,index=1` | Flash bank 1 at `0x04000000`. Holds the U-Boot environment. QEMU writes changes back to `flash1.img`, which is why `saveenv` survives a full QEMU restart. Both banks must be exactly 64 MiB. |
| `-drive if=none,id=disk0` | Declares the disk image without attaching it to a default bus. |
| `-device virtio-blk-device` | Attaches it over virtio-**mmio** (described in the DT), so neither U-Boot nor Linux needs PCI to find it. U-Boot calls it `virtio 0`; Linux calls it `/dev/vda`. |
| `-netdev user` + `virtio-net-device` | User-mode NAT networking. Unused in Stage 1; Stage 3 uses it to fetch bundles. |
| `-nographic` | No display. The PL011 UART and the QEMU monitor share stdio. Tests use `-display none -serial stdio -monitor none` instead, so stdin goes only to the UART. |

## Memory map used by the boot flow

| Address | What lives there | Source |
|---|---|---|
| `0x0000_0000` | U-Boot (pflash0) | QEMU virt |
| `0x0400_0000` | U-Boot env, one 256 KiB sector (pflash1) | `CONFIG_ENV_ADDR` |
| `0x0900_0000` | PL011 UART (`ttyAMA0`, `earlycon`) | QEMU virt |
| `0x4000_0000` | Start of RAM; QEMU's generated DTB | QEMU virt |
| `0x4020_0000` | `scriptaddr`: boot.scr | U-Boot qemu-arm env |
| `0x4040_0000` | `kernel_addr_r`: Image (must be smaller than 60 MiB) | U-Boot qemu-arm env |
| `0x4400_0000` | `ramdisk_addr_r`: initramfs | U-Boot qemu-arm env |

## U-Boot configuration (`configs/uboot-qemu-ota.fragment`)

| Option | Why |
|---|---|
| `CONFIG_BOOTCOUNT_LIMIT=y` | Counts boot attempts. Once `bootcount > bootlimit`, U-Boot runs `altbootcmd` instead of `bootcmd`. This is the hook for the Stage 3 A/B rollback. |
| `CONFIG_BOOTCOUNT_ENV=y` | Stores the counter in the env, because QEMU has no register that survives a reset. The counter is only saved to flash while `upgrade_available=1`, so ordinary boots never write to flash. Linux (RAUC) clears it after a good boot. |
| `CONFIG_BOOTCOUNT_BOOTLIMIT=3` | Default `bootlimit`: three failed tries of a new slot, then fall back. |
| `CONFIG_ENV_IS_IN_FLASH=y` | Env lives in NOR flash through the CFI driver. Already on in `qemu_arm64_defconfig`; pinned here so the dependency is explicit. |
| `CONFIG_ENV_ADDR=0x4000000` | First sector of pflash1. Keeps the env off the bootloader bank. |
| `CONFIG_ENV_SIZE` / `ENV_SECT_SIZE=0x40000` | 256 KiB, one erase sector of QEMU's flash. |
| `CONFIG_SYS_FLASH_CFI_WIDTH_32BIT=y` | **Fixes flash detection.** QEMU's flash is two x16 chips on a 32-bit bus, and its device tree says `bank-width = <4>`. U-Boot's CFI driver ignores that property and probes port widths upwards from this setting, keeping the first that answers. From the 8-bit default it settles on 16 bits and sees only half of each bank (`Flash: 64 MiB`, 128 KB sectors). Starting at 32 bits gives the real geometry, the same one Linux reports: `Flash: 128 MiB`, 256 KB sectors. Word writes become 4 bytes instead of 2, so `saveenv` drops from **61 s to 28 s**. |
| `# CONFIG_SYS_FLASH_USE_BUFFER_WRITE is not set` | **Works around a QEMU bug.** Buffered writes fail with `Flash buffer write timeout at address 4000000`, and QEMU logs `Write to buffer emulation is flawed` (run with `-d unimp`). This is [QEMU issue #2343](https://gitlab.com/qemu-project/qemu/-/issues/2343), fixed in QEMU 9.0.1 / 9.1 but still present in Ubuntu 24.04's QEMU 8.2 and on GitHub's `ubuntu-24.04` runners. With a fixed QEMU, set it to `y` for near-instant `saveenv`. U-Boot always rewrites the whole 256 KB sector (`env/flash.c`), so with word writes 28 s is the floor. |
| `CONFIG_USE_BOOTCOMMAND` / `CONFIG_BOOTCOMMAND` | Replaces the default `bootflow scan` with one fixed path: `load virtio 0:1 boot.scr` and `source` it. A fixed boot path is predictable, and the Stage 3 slot selection needs that. |
| `CONFIG_BOOTDELAY=2` | Gives a 2-second window to drop into the shell. |
| `CONFIG_SUPPORT_RAW_INITRD=y` | Lets `booti` take a plain cpio.gz as `addr:size`, with no `mkimage` wrapper. |

`scripts/verify-config.sh` runs after every `olddefconfig` and fails the
build if Kconfig quietly dropped any requested option because of an unmet
dependency.

## Kernel version

The default is **Linux 6.18 LTS** from the kernel.org stable tree, currently
v6.18.67 (`LINUX_VERSION`, `LINUX_REPO`). 6.18 is the newest long-term kernel,
with a projected EOL of December 2028. Products ship an LTS kernel and take its
point releases, rather than chasing mainline.

This stage originally used mainline v7.3. Stage 3 forced the change:
**Linux 6.19 changed the dm-verity status format**, and Debian 13's RAUC 1.13
rejects it (`Unexpected dm-verity status 'V -'`). The fix is in RAUC 1.15.1,
which Debian stable doesn't ship. Matching the kernel to the distribution's
userspace is the realistic answer. Don't raise `LINUX_VERSION` past 6.18
unless RAUC is ≥ 1.15.1.

## Kernel configuration

Two configs, picked with `KCONFIG=`. Both get `configs/linux-qemu-ota.fragment`
on top, and both pass the same tests.

With today's default (6.18.67 LTS, minimal, 2 cores) the kernel builds in
**6 min 33 s**, the Image is **9.1 MiB**, and `/init` starts at **0.53 s**.
The comparison below was measured earlier with v7.3; the minimal/defconfig
proportions are the same.

| | `KCONFIG=minimal` (default) | `KCONFIG=defconfig` |
|---|---|---|
| Base | `allnoconfig` + `linux-qemu-virt-minimal.fragment` | arm64 `defconfig` |
| Options enabled (`=y`) | 619 | 3,301 |
| Object files compiled | 1,196 | 4,501 |
| Build time, 2 cores (`make kernel JOBS=2`) | **6 min 42 s** | 32 min |
| `Image` size | **9.6 MiB** | 50.2 MiB |
| Kernel start → `/init` (QEMU TCG) | **0.49 s** | 1.11 s |
| Build time, VirtualBox VM (2 vCPU, 4 GB RAM) | **9 min 56 s** | ~60 min |
| Kernel start → `/init`, VirtualBox VM | **0.77 s** | 2.17 s |
| `make test`, VirtualBox VM | **5 min 6 s** | 15+ min |
| Use it for | development, CI | reference build; proves the OTA options work on a stock config |

### `linux-qemu-virt-minimal.fragment`: the board

`allnoconfig` turns off everything, including the parent menus that `defconfig`
leaves on, so this file lists only what QEMU virt actually has and what
userspace needs. arm64 itself selects the GIC, arch timer, PSCI and AMBA bus,
so they are not listed.

* **Board devices**: `SERIAL_AMBA_PL011` (+console) for `ttyAMA0`, `RTC_DRV_PL031` + `RTC_HCTOSYS` (sets the clock from the RTC at boot; without it the clock is wrong and RAUC rejects certificates as "not yet valid", see Stage 3), `PCI_HOST_GENERIC` (ECAM; the i6300esb watchdog sits on PCI), `HW_RANDOM`.
* **Parent menus** that would otherwise hide the OTA options: `VIRTIO_MENU`, `BLK_DEV`, `NETDEVICES`, `NET_CORE`, `MISC_FILESYSTEMS`. `verify-config.sh` caught each of these as a `MISSING:` line on the first attempt.
* **Networking**: `NET`, `UNIX`, `INET`, `IPV6`, `PACKET`.
* **Filesystems**: `TMPFS` (+ACL, xattr), `AUTOFS_FS`, `EXT4_FS_POSIX_ACL`, `NLS_CODEPAGE_437` + `NLS_ISO8859_1` (vfat mounts fail without them), `CRYPTO_SHA256` (dm-verity).
* **systemd requirements** for Stage 2: cgroups (`MEMCG`, `CGROUP_PIDS`, `CGROUP_BPF`, ...), `BPF_SYSCALL`, namespaces, `SECCOMP`, `FHANDLE`, `INOTIFY_USER`, `SIGNALFD`, `TIMERFD`, `EPOLL`.
* **Debugging**: `KALLSYMS` (readable backtraces), `IKCONFIG_PROC` (`zcat /proc/config.gz` shows the running config), `PRINTK_TIME`.

### `linux-qemu-ota.fragment`: what the OTA stack needs (both configs)

All built-in (`=y`), because there is no `/lib/modules` at the point where they are needed:

* **virtio**: `VIRTIO_MMIO`, `VIRTIO_PCI`, `VIRTIO_BLK`, `VIRTIO_NET`, `VIRTIO_CONSOLE`, `HW_RANDOM_VIRTIO`
* **A/B rootfs and RAUC**: `BLK_DEV_LOOP`, `SQUASHFS` (+XZ, ZSTD), `OVERLAY_FS`, `EXT4_FS`, `VFAT_FS`, `EFI_PARTITION`
* **RAUC verity bundles**: `BLK_DEV_DM`, `DM_VERITY`
* **U-Boot env from Linux** (`fw_printenv`, RAUC's `uboot` backend): `MTD`, `MTD_CFI_INTELEXT`, `MTD_PHYSMAP_OF`. Both pflash banks appear as one device, `mtd0: 08000000 00040000 "0.flash"`, so the Stage 3 `/etc/fw_env.config` line is `/dev/mtd0 0x4000000 0x40000 0x40000`.
* **Rollback watchdog** for Stage 3: `WATCHDOG`, `I6300ESB_WDT`
* `LOCALVERSION="-arm64-ota"`, so `uname -r` shows which build is running.

## Verification

`make test` runs two checks and writes serial logs to `logs/`:

1. **`test-boot.sh`**: one headless cold boot. It checks that these milestones
   appear on the console **in this order**: U-Boot banner → `stage1 boot.scr` →
   `Starting kernel` → `Linux version` → `STAGE1 USERSPACE OK` → squashfs and
   overlay present → `STAGE1 POWEROFF`. QEMU must also exit cleanly on its own.
2. **`test-env.exp`**: three separate QEMU processes. (1) Interrupt autoboot,
   write a random marker, set `upgrade_available=1` and `bootcount=0`, then run
   `saveenv` and `poweroff`. (2) Boot unattended all the way to Linux; boot.scr
   must report `bootcount=1`. (3) Interrupt again; the marker must read back
   and `bootcount` must be `2`. The env is then restored.

With `KCONFIG=minimal`, the whole `make test` takes about 2 minutes on a
2-core host (each `saveenv` is ~28 s; see the U-Boot table). Inside a small
VirtualBox VM expect several times that.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Flash buffer write timeout at address 4000000` | Buffered CFI writes are on with a QEMU older than 9.0.1. Keep `CONFIG_SYS_FLASH_USE_BUFFER_WRITE` disabled. |
| `Flash: 64 MiB` and `(16 x 16)` in `flinfo` | U-Boot probed the wrong bus width. Make sure `CONFIG_SYS_FLASH_CFI_WIDTH_32BIT=y` survived (`make uboot` runs `verify-config.sh`). The expected output is `Flash: 128 MiB` and `(32 x 16)`. |
| `MISSING: wanted 'CONFIG_...'` during a build | Kconfig dropped an option because a dependency is off. With `KCONFIG=minimal` this is usually a parent menu (e.g. `VIRTIO_MENU`, `BLK_DEV`, `NET_CORE`, `MISC_FILESYSTEMS`). Find it with `grep -n "config FOO" -B5 -A10 src/linux/**/Kconfig` or `make O=out/linux-minimal ARCH=arm64 menuconfig` → `/FOO`. |
| `saveenv` / `make test-env` very slow | Expected inside small VMs: every word written to flash is emulated in software. The test allows 15 minutes per step. |
| `*** Warning - bad CRC, using default environment` | Normal on first boot or after `make reset-env`. The first `saveenv` fixes it. |
| QEMU: `device requires 67108864 bytes, block backend provides …` | A pflash image is not exactly 64 MiB. Rebuild it with `make flash` / `make reset-env`. |
| Boots in 32-bit mode / no output | `-cpu` is missing. Use `cortex-a57` or `max`. |
| `boot.scr failed, dropping to shell` | No disk, or partition 1 is not FAT. Check with `virtio info` and `ls virtio 0:1`. |
| Kernel hangs after `Starting kernel ...` | Usually the wrong DTB address. Pass `${fdtcontroladdr}` as booti's third argument. |
| Old env overrides a new `CONFIG_BOOTCOMMAND` | A saved env takes priority over compiled-in defaults. Run `make reset-env` or `env default -a; saveenv`. |
