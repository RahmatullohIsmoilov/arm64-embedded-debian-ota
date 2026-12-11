# Stage 2: Debian ARM64 A/B image with debos

A declarative [debos](https://github.com/go-debos/debos) recipe builds a
Debian 13 (trixie) ARM64 disk image with an A/B partition layout. The Stage 1
U-Boot and kernel boot it on QEMU virt, systemd runs as PID 1, and Linux can
read and write the U-Boot environment in flash with `fw_printenv` /
`fw_setenv`. RAUC (Stage 3) uses exactly that path to switch slots.

```
 virtio disk (GPT, 3.7 GiB sparse, ~370 MiB on disk)
 ┌─ p1 boot ─────┬─ p2 rootfs_a ──────┬─ p3 rootfs_b ──────┬─ p4 data ────┐
 │ vfat 128 MiB  │ ext4 1.5 GiB       │ ext4 1.5 GiB       │ ext4 512 MiB │
 │ boot.scr      │ Debian + systemd   │ empty: written by  │ /data, kept  │
 │ (picks slot)  │ /boot/Image        │ the first update   │ across OTAs  │
 └───────────────┴────────────────────┴────────────────────┴──────────────┘
        ▲                  ▲
 U-Boot bootcmd     boot.scr: BOOT_ORDER="A B" → load virtio 0:2 /boot/Image
 (Stage 1)          → root=PARTLABEL=rootfs_a rauc.slot=A
```

## Quick start (Ubuntu 22.04/24.04 x86_64)

```bash
make -C ../01-uboot-kernel-bsp deps   # Stage 1 toolchain, if not done yet
make deps     # debos, qemu-user-static, Debian keyring, expect, ssh client
make image    # build/debian-arm64-ab.img (also builds Stage 1 U-Boot + kernel)
make test     # headless acceptance test (17 checks, ~1.5 min here)
make run      # interactive: log in as root / root, Ctrl-A X quits
make ssh      # from a second terminal while `make run` is up (port 2222)
```

| Variable | Default | Meaning |
|---|---|---|
| `SUITE` | `trixie` | Debian release (`bookworm` also works) |
| `MIRROR` | `https://deb.debian.org/debian` | Any Debian mirror, e.g. a local apt cache or `snapshot.debian.org` for a frozen build |
| `KCONFIG` | `minimal` | which Stage 1 kernel goes into the image |
| `DEBOS_MODE` | auto | `kvm` if `/dev/kvm` is usable, else `host` (see below) |

**How debos runs.** debos normally builds inside a throwaway "fakemachine"
VM, which needs KVM. Most VirtualBox VMs and CI containers have none, so the
Makefile then runs `sudo debos --disable-fakemachine`: the same recipe,
executed directly on the host as root. Measured here (2 cores, no KVM): about
9 minutes per clean build, 3.5 min of it debootstrap and 5.3 min package
installation, with all ARM64 code running under `qemu-user` emulation.

`make test` attaches the disk with `snapshot=on`, so tests never modify
`build/debian-arm64-ab.img`. `make run` boots the image read-write.

## Layout

```
02-debos-ab-image/
├── Makefile
├── debos-arm64-ab.yaml              # the recipe
├── boot.cmd                         # A/B slot selection -> boot.scr (boot partition)
├── overlays/
│   ├── rootfs/etc/fw_env.config     # where the U-Boot env lives (for fw_* and RAUC)
│   ├── rootfs/etc/systemd/network/  # DHCP on the virtio NIC
│   ├── rootfs/etc/ssh/sshd_config.d # dev-only root password login
│   ├── rootfs/data/README           # content of the data partition
│   └── post-deploy/etc/fstab        # slot-independent fstab (PARTLABELs)
├── scripts/test-image.exp           # acceptance test
└── logs/test-image.log              # serial log of a passing run
```

## Recipe walkthrough (`debos-arm64-ab.yaml`)

| Action | What it does |
|---|---|
| `debootstrap` | Debian `minbase` for arm64, **with `check-gpg: true` and an explicit keyring file**. On an Ubuntu host without `debian-archive-keyring`, debootstrap would otherwise only warn and install unverified packages. Pointing at the file makes that case fail. |
| `apt` | `systemd-sysv udev dbus systemd-resolved rauc rauc-service u-boot-tools libubootenv-tool mtd-utils e2fsprogs openssh-server ca-certificates` and a few debugging tools, with `recommends: false` to stay small. |
| `overlay` ×3 | Config files; the Stage 1 kernel as `/boot/Image` and U-Boot's default env as `/etc/u-boot-initial-env`; `boot.scr` into `/uboot`, the directory that becomes the boot partition. |
| `run` (chroot) | Hostname, root password, enables networkd/resolved/ssh, masks `systemd-firstboot` and `systemd-modules-load`, empties `machine-id`, deletes SSH host keys (see below). |
| `image-partition` | 4-partition GPT. Partition names become GPT `PARTLABEL`s and filesystem labels. `rootfs_b` has no mountpoint, so it is formatted but left empty. |
| `filesystem-deploy` | Copies the rootfs into the partitions by mountpoint (`/`, `/uboot`, `/data`). |
| `overlay` (post-deploy) | Replaces the UUID-based fstab debos generated with a slot-independent one. |

## Design decisions (and what went wrong without them)

**The kernel lives inside each slot, not in the boot partition.** With the
kernel in the shared boot partition, an update would have to overwrite it in
place, so a failed update could pair rootfs A with kernel B, and a rollback
couldn't bring back the old kernel. Keeping `/boot/Image` inside `rootfs_a` /
`rootfs_b` lets RAUC replace kernel and rootfs together and roll both back
together. The boot partition holds only `boot.scr`, which picks the slot.
U-Boot reads the kernel straight from ext4 (`load virtio 0:2 ... /boot/Image`).
QEMU generates the device tree, so there is no DTB file to ship.

**Slot selection uses RAUC's U-Boot convention.** `boot.scr` reads
`BOOT_ORDER` ("A B" if unset) and boots the first slot. It passes
`rauc.slot=A` on the kernel command line so RAUC knows which slot is running.
Stage 3 adds the `BOOT_A_LEFT` / `BOOT_B_LEFT` attempt counters.

**Root is found by `PARTLABEL`, not UUID.** `root=PARTLABEL=rootfs_a` works
without an initramfs, because the kernel resolves GPT labels itself. The fstab
has no root entry and uses `PARTLABEL=data` for `/data`, so the same rootfs
image boots unchanged from either slot. debos's generated fstab used rootfs_a's
UUID, which would break slot B.

**`fw_printenv` comes from `libubootenv-tool`.** Since Debian 13,
`u-boot-tools` only ships `mkimage` and related tools; `fw_printenv` and
`fw_setenv` are in `libubootenv-tool`. Both are installed.

**`rauc-service` is listed separately.** Debian splits RAUC into `rauc`
(the binary) and `rauc-service` (`rauc.service` plus its D-Bus policy).
Without the service, `rauc install` and `rauc status mark-good` fail with
"Failed to contact rauc service".

**`/etc/u-boot-initial-env` ships U-Boot's defaults.** On a new device the
env bank has never been saved, so U-Boot runs on its compiled-in defaults.
Without this file, the first `fw_setenv` (e.g. RAUC switching slots) would
write an env holding only that one variable. U-Boot would then load that
valid env, find no `bootcmd`, and not boot. Stage 1 now generates the file with
U-Boot's own `make u-boot-initial-env`, so it always matches the binary.

**`udev` is listed explicitly.** `minbase` doesn't include it, and nothing
pulls it in with `recommends: false`. Without it systemd never sees a device:
the first build timed out after 90 s waiting for `/dev/ttyAMA0` (no login
prompt) and `/dev/disk/by-partlabel/data`.

**First-boot identity.** `machine-id` is emptied and SSH host keys are deleted
at build time, so every device generates its own on first boot instead of
sharing the build machine's. Debian's `ssh.service` runs `sshd -t` before
anything else, which fails without keys, so the drop-in resets `ExecStartPre`
to run `ssh-keygen -A` first.

**Masked units.** `systemd-firstboot` would stop a headless boot to ask for
locale and timezone on the serial console. `systemd-modules-load` fails on a
kernel without module support (Stage 1's minimal kernel is monolithic).

**Debian 13 "trixie" by default.** trixie is the current stable release.
bookworm is oldstable: its last point release was 12.15 (July 2026) and it is
on LTS-only support. trixie also has RAUC 1.13 and systemd 257. `SUITE=bookworm`
still works.

## `/etc/fw_env.config`

```
/dev/mtd0    0x4000000  0x40000    0x40000
```

QEMU virt has two 64 MiB flash banks: U-Boot at `0x00000000` and the env at
`0x04000000`. Linux's `physmap-flash` driver concatenates them into **one**
device, `mtd0` (`/proc/mtd`: `mtd0: 08000000 00040000 "0.flash"`), so the env
is at offset `0x4000000` *inside* `mtd0`, not on a separate `mtd1`. Size and
erase block (256 KiB) must match the Stage 1 U-Boot's `CONFIG_ENV_SIZE` /
`CONFIG_ENV_SECT_SIZE`.

## Verification (`make test`)

17 checks over two cold boots (log: `logs/test-image.log`):

1. U-Boot writes `uboot_marker` with `saveenv`, then `boot` → `boot.scr`
   selects **slot A**.
2. systemd is PID 1; kernel cmdline has `root=PARTLABEL=rootfs_a rauc.slot=A`.
3. `/` is `/dev/vda2`, `/data` is `/dev/vda4`; GPT labels are
   `boot rootfs_a rootfs_b data`.
4. `systemctl is-system-running` returns **`running`** (no failed units).
5. `rauc --version` works; `/proc/mtd` shows the 128 MiB flash.
6. A blank, never-saved env falls back to `/etc/u-boot-initial-env`.
7. **U-Boot → Linux:** `fw_printenv uboot_marker` shows the value U-Boot saved.
8. **Linux → flash:** `fw_setenv linux_marker …` succeeds, and `bootcmd` is
   still there afterwards.
9. SSH login through QEMU's port forward (host 2222 → guest 22).
10. **Linux → U-Boot:** after a cold restart, U-Boot's `printenv` shows
    `linux_marker`. The env is then cleaned up.

Linux's flash driver uses buffered writes (`Using buffer write method` in the
boot log), and check 10 shows they work with QEMU 8.2. The QEMU bug that
forced U-Boot to word writes (Stage 1) doesn't affect Linux's write pattern.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `W: Cannot check Release signature` / `keyring … not found` | Install `debian-archive-keyring` (`make deps`). The recipe refuses to build unverified. |
| `fakemachine not supported, running on the host!` | Normal without KVM; the Makefile already passes `--disable-fakemachine` with `sudo`. |
| `Failed to stat /dev/disk` / nspawn errors | The build host has no udev or no systemd (containers). Build on a normal Ubuntu install or VM. |
| `boot mount failed: no such device` | The build host's kernel can't mount vfat (some containers). A normal Ubuntu kernel loads `vfat` automatically. |
| `Timed out waiting for device /dev/ttyAMA0`, no login prompt | `udev` missing from the image; it must be in the package list. |
| `Cannot read environment, using default` from `fw_printenv` | The env bank was never saved (new device or `make reset-env`). Values come from `/etc/u-boot-initial-env`; the first `fw_setenv` or U-Boot `saveenv` creates it. |
| `fw_printenv`: `Cannot open /dev/mtd0` | Kernel without `CONFIG_MTD_PHYSMAP_OF` / `MTD_CFI_INTELEXT` (Stage 1 OTA fragment), or the image booted with a different kernel. |
| `ssh.service` fails on boot | The drop-in in `/etc/systemd/system/ssh.service.d/` must reset `ExecStartPre=` so `ssh-keygen -A` runs before `sshd -t`. |
| `make ssh`: connection refused | Only works while `make run` is running; the first boot also spends a few seconds generating host keys. |
| `exit status 126` right after debootstrap's downloads | ARM64 emulation isn't active. `make check-binfmt` (run automatically before every image build) says what to do: `sudo systemctl restart systemd-binfmt`. `make deps` now does this itself. |
| `make image` rebuilds every time | It shouldn't: it rebuilds only when the recipe, overlays, `boot.cmd` or the Stage 1 kernel/env change. Ask make for the reason: `make --debug=b -n image`. |
