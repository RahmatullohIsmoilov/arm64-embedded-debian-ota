# Stage 3: RAUC A/B OTA updates with automatic rollback

Signed [RAUC](https://rauc.io) update bundles move the Stage 2 device from
slot A to slot B. U-Boot's attempt counters make sure a bad update can never
leave the device stuck: if the new slot doesn't reach a healthy, committed
state within 3 boots, U-Boot falls back to the previous slot by itself.

```
 rauc install bundle.raucb        U-Boot boot.scr (every boot)          Linux (after multi-user.target)
 ───────────────────────────      ───────────────────────────────       ───────────────────────────────
 verify signature (dev CA)        pick first slot in BOOT_ORDER         ota-health-check: no failed units?
 dm-verity mount of the payload   with BOOT_x_LEFT > 0                    yes → rauc status mark-good
 write ext4 image → other slot    BOOT_x_LEFT -= 1, saveenv                     → BOOT_x_LEFT = 3 (committed)
 resize2fs to full partition      boot it with rauc.slot=x, panic=5       no  → FailureAction=reboot
 BOOT_ORDER="new old",                                                  panic / hang (watchdog) → reboot
 BOOT_new_LEFT=3                  all attempts used → skip that slot = ROLLBACK
```

**Mandatory proof artifact:** [`logs/rollback-proof.log`](logs/rollback-proof.log),
extracted from the full serial capture [`logs/ota-serial.log`](logs/ota-serial.log).

## Quick start

```bash
make deps        # Stage 2 deps + rauc, squashfs-tools, openssl (host side)
make keys        # development CA + signing key in pki/ (git-ignored)
make all         # image (Stage 2 recipe + this stage's overlay), 3 bundles, update disk
make test        # A -> B update, broken update -> automatic rollback   (~6 min here)
make test-all    # ... plus the "unhealthy systemd" rollback case        (~11 min here)
make run         # interactive; bundles are on a second disk:
                 #   mount /dev/disk/by-label/updates /mnt && rauc install /mnt/update-v2.raucb
```

Measured here (2 cores, no KVM): bundles build in about 50 s (80 MB each),
`make test-all` takes 10 min 44 s. Every boot spends about 30 s in `saveenv`,
because QEMU 8.2's flash only supports word-by-word writes (see Stage 1), and
this stage writes the env on every boot by design.

## Layout

```
03-rauc-ota-rollback/
├── Makefile
├── boot.cmd                                  # RAUC A/B state machine (-> boot.scr)
├── rootfs-overlay/                           # layered onto the Stage 2 rootfs
│   ├── etc/rauc/system.conf                  # slots, U-Boot backend, keyring, verity-only
│   ├── etc/systemd/system/rauc-mark-good.service
│   ├── etc/systemd/system.conf.d/10-watchdog.conf
│   └── usr/local/sbin/ota-health-check
├── scripts/
│   ├── gen-dev-keys.sh                       # dev CA + signing cert (EC P-256)
│   ├── make-bundles.sh                       # update-v2 / broken-init / unhealthy bundles
│   ├── test-ota.exp                          # end-to-end test, one QEMU process
│   └── extract-proof.sh                      # serial log -> rollback-proof.log
└── logs/                                     # ota-serial.log, rollback-proof.log
```

The image is built by **Stage 2's recipe and Makefile**: this stage only
passes `extra_overlay` (its files plus the CA certificate, `/etc/ota-version`
and the new `boot.scr`) and `extra_enable=rauc-mark-good.service`. One recipe,
no copy to drift out of sync.

## The pieces

### `boot.cmd`: RAUC's U-Boot state machine
The variables are RAUC's standard U-Boot contract: `BOOT_ORDER` (e.g.
`"A B"`) and `BOOT_A_LEFT` / `BOOT_B_LEFT` (attempts left, default 3). On each
boot the script takes the first slot in `BOOT_ORDER` that still has attempts,
decrements its counter, **saves the env before booting** (so a panic or hang
still counts), and boots it with `rauc.slot=<A|B>` and `panic=5`. A slot with
0 attempts is skipped: that's the rollback. If both slots are at 0, it resets
both to 3 and retries rather than sitting dead. The `== RAUC: ... ==` lines it
prints are what the proof log is made of.

### `system.conf`
`bootloader=uboot` (RAUC drives `BOOT_ORDER`/`BOOT_x_LEFT` through
`fw_setenv`, using Stage 2's `/etc/fw_env.config`), slots by GPT
`PARTLABEL`, `bundle-formats=-plain` (dm-verity bundles only),
`resize=true` (bundles carry a shrunk ext4 that RAUC grows to the partition),
and `data-directory=/data/rauc` (slot status on the shared data partition).

### `rauc-mark-good.service` + `ota-health-check`
Runs after `multi-user.target`. `ota-health-check` requires the target to be
active and **no failed units**. Only then does `rauc status mark-good` commit
the slot (its counter goes back to 3). If the check fails,
`FailureAction=reboot` reboots, and U-Boot counts another failed attempt.
Product-specific checks (application up, self-test) belong in
`ota-health-check`. The verdict is also printed on the console, so it shows up
in the serial log.

### Watchdog
QEMU's `i6300esb` watchdog plus systemd's `RuntimeWatchdogSec=30s`: if
userspace hangs, the board resets and that boot counts as failed, like a panic.

### Keys (`gen-dev-keys.sh`)
A development CA (`ca.cert.pem`, installed as the device keyring) and a leaf
signing certificate issued by it. EC P-256, private keys `0600` in `pki/`,
which is git-ignored. In production the CA key stays offline (HSM), and dev
and release keyrings are kept separate.

### Bundles (`make-bundles.sh`)
All three are built from the image's `rootfs_a` partition, edited with
`debugfs`, so no root or loop mounts are needed:

| Bundle | Change | What happens on the device |
|---|---|---|
| `update-v2.raucb` | `/etc/ota-version` = 2.0.0 | boots, passes the health check, gets committed |
| `update-broken-init.raucb` | `/sbin/init` is a script that exits 1 | kernel panic "Attempted to kill init" on every boot → 3 attempts → rollback |
| `update-unhealthy.raucb` | adds `ota-demo-fail.service` (fails) to multi-user | systemd boots, health check fails, reboot → 3 attempts → rollback |

All three are correctly signed and install cleanly. The failure only shows up
at boot, which is exactly what the attempt counters exist for. Bundles use
`verity` format and zstd squashfs, and are verified against the CA after
building.

## Verification (`make test` / `make test-all`)

One QEMU process for the whole run, so guest reboots keep the disk state. The
disk is attached with `snapshot=on` (the image stays pristine) and the env
starts erased.

1. Slot A boots v1.0.0; the clock comes from the RTC; `rauc-mark-good` commits
   A; `rauc status` says booted from A; `/dev/watchdog0` exists.
2. `rauc install update-v2.raucb` → `BOOT_ORDER="B A"`, `BOOT_B_LEFT=3`.
3. Slot B boots v2.0.0 and is committed; its filesystem was grown to the full
   1.5 GiB.
4. `rauc install update-broken-init.raucb` → written to A, `BOOT_ORDER="A B"`.
5. **Rollback:** three kernel panics on A (counter 2 → 1 → 0), `slot A has no
   attempts left`, B boots v2.0.0 again and is committed. `rauc status`
   reports A `bad`, holding `2.0.1-broken-init`.
6. (`test-all`) `update-unhealthy.raucb` into A: three boots where the health
   check names `ota-demo-fail.service`, `rauc-mark-good` refuses, and systemd
   reboots; then rollback to B.

## Problems found on the way (and how they were fixed)

Each of these broke the OTA path at some point while building this stage.
They're the kind of integration issues an OTA project actually runs into:

| Symptom | Root cause | Fix |
|---|---|---|
| `rauc install`: *Failed to contact rauc service* | Debian ships `rauc` (binary) and `rauc-service` (unit + D-Bus policy) separately | Stage 2 installs `rauc-service` |
| *signature verification failed: certificate is not yet valid*; device date in April 2026 | minimal kernel without `CONFIG_RTC_HCTOSYS`: clock never read from the RTC, systemd only bumps it to its build date | `RTC_HCTOSYS=y` in the minimal fragment; the test checks the date |
| *Unexpected dm-verity status 'V -' (instead of '\0')* | Linux ≥ 6.19 changed dm-verity's status output; Debian 13's RAUC 1.13 predates the fix (RAUC 1.15.1) | Stage 1 moved to **Linux 6.18 LTS** (supported to Dec 2028), as a product would |
| *failed to mount bundle: Invalid argument* | `mksquashfs` defaults to gzip; the kernel only has squashfs XZ/ZSTD | bundles built with `--mksquashfs-args="-comp zstd"` |
| *Failed to run resize2fs: No such file* | `e2fsprogs` isn't in debootstrap's `minbase` | Stage 2 installs `e2fsprogs` (also gives systemd its ext4 `fsck`) |
| debootstrap *exit status 126* on a fresh host | ARM64 binfmt handler installed but not active | `make deps` restarts `systemd-binfmt`; `make check-binfmt` guards every build |

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Verifying signature failed` | Bundle signed with other keys than the image's CA (e.g. `pki/` regenerated after building the image). Rebuild the image, or keep `pki/`. Also check `date` on the device. |
| `Compatible mismatch` | `compatible=` in `system.conf` and the bundle manifest differ; the Makefile reads it from `system.conf`. |
| Slot stays at `BOOT_x_LEFT=2` after a good boot | `rauc-mark-good` didn't run or failed: `journalctl -b -u rauc-mark-good`, `systemctl --failed`. |
| Device reboots in a loop on a good image | Some unrelated unit fails, so the health check refuses forever. Find it with `systemctl --failed` from the U-Boot-selected *other* slot, or relax `ota-health-check`. |
| Each boot pauses ~30 s at `Saving Environment to Flash` | Expected with QEMU < 9.0.1: word-by-word flash writes (Stage 1 README). |
| `mount: /mnt: can't find LABEL=updates` | `make run` attaches the update disk; booting the image some other way doesn't. |
