# Stage 3 boot script: RAUC's U-Boot A/B state machine with attempt counters.
# Compiled to boot.scr, installed on the boot partition; replaces Stage 2's.
#
# Variables (stored in the U-Boot env in pflash, shared with Linux via fw_setenv):
#   BOOT_ORDER   slots in priority order, e.g. "A B"
#   BOOT_A_LEFT  boot attempts slot A still has (0 = slot considered bad)
#   BOOT_B_LEFT  same for slot B
#
# Every boot: take the first slot in BOOT_ORDER that still has attempts,
# decrement its counter, SAVE the env, then boot it. Linux resets the counter
# to 3 with `rauc status mark-good` once the system is healthy. A slot that
# keeps failing before that point (kernel panic, broken init, health check
# failure + reboot) burns its attempts and U-Boot falls through to the next
# slot in BOOT_ORDER: automatic rollback.
#
# `rauc install` writes the inactive slot, then sets BOOT_ORDER so that slot
# comes first with a fresh BOOT_x_LEFT=3.

test -n "${BOOT_ORDER}"  || setenv BOOT_ORDER "A B"
test -n "${BOOT_A_LEFT}" || setenv BOOT_A_LEFT 3
test -n "${BOOT_B_LEFT}" || setenv BOOT_B_LEFT 3

echo "== RAUC: BOOT_ORDER=[${BOOT_ORDER}] BOOT_A_LEFT=${BOOT_A_LEFT} BOOT_B_LEFT=${BOOT_B_LEFT} =="

setenv rauc_slot
for BOOT_SLOT in ${BOOT_ORDER}; do
    if test -z "${rauc_slot}"; then
        if test "${BOOT_SLOT}" = "A"; then
            if test ${BOOT_A_LEFT} -gt 0; then
                setexpr BOOT_A_LEFT ${BOOT_A_LEFT} - 1
                setenv rauc_slot A
                setenv rootpart 2
                setenv rootlabel rootfs_a
                echo "== RAUC: booting slot A, ${BOOT_A_LEFT} attempts left after this one =="
            else
                echo "== RAUC: slot A has no attempts left, skipping it =="
            fi
        elif test "${BOOT_SLOT}" = "B"; then
            if test ${BOOT_B_LEFT} -gt 0; then
                setexpr BOOT_B_LEFT ${BOOT_B_LEFT} - 1
                setenv rauc_slot B
                setenv rootpart 3
                setenv rootlabel rootfs_b
                echo "== RAUC: booting slot B, ${BOOT_B_LEFT} attempts left after this one =="
            else
                echo "== RAUC: slot B has no attempts left, skipping it =="
            fi
        fi
    fi
done

if test -z "${rauc_slot}"; then
    # Both slots exhausted: better to keep retrying than to sit dead.
    echo "== RAUC: no slot has attempts left, resetting both to 3 and rebooting =="
    setenv BOOT_A_LEFT 3
    setenv BOOT_B_LEFT 3
    saveenv
    reset
fi

# Persist the decremented counter BEFORE booting: a hang or panic must count.
saveenv

if load virtio 0:${rootpart} ${kernel_addr_r} /boot/Image; then
    # panic=5: a kernel panic (e.g. broken init) reboots after 5 s, so the
    # failed attempt is counted instead of hanging forever.
    setenv bootargs "console=ttyAMA0,115200 earlycon=pl011,0x9000000 root=PARTLABEL=${rootlabel} rootfstype=ext4 rootwait rw panic=5 rauc.slot=${rauc_slot} ${extra_bootargs}"
    booti ${kernel_addr_r} - ${fdtcontroladdr}
fi
echo "== RAUC: slot ${rauc_slot} has no bootable kernel, attempt counted, rebooting =="
reset
