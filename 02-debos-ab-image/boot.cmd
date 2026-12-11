# Stage 2 A/B boot script -> boot.scr on GPT partition 1 (boot, vfat).
# Sourced by the Stage 1 U-Boot's CONFIG_BOOTCOMMAND.
#
# Slot selection uses RAUC's U-Boot convention: BOOT_ORDER lists slots in
# priority order, the first one is booted. Default "A B" boots rootfs_a.
# Stage 3 adds the BOOT_A_LEFT/BOOT_B_LEFT attempt counters for rollback.
#
#   slot A -> virtio 0:2  PARTLABEL=rootfs_a
#   slot B -> virtio 0:3  PARTLABEL=rootfs_b
#
# The kernel lives INSIDE each slot (/boot/Image), so an update replaces
# kernel + rootfs together and a rollback restores both.

if test -z "${BOOT_ORDER}"; then
    setenv BOOT_ORDER "A B"
fi

setenv rauc_slot
for s in ${BOOT_ORDER}; do
    if test -z "${rauc_slot}"; then
        setenv rauc_slot ${s}
    fi
done

if test "${rauc_slot}" = "B"; then
    setenv rootpart 3
    setenv rootlabel rootfs_b
else
    setenv rauc_slot A
    setenv rootpart 2
    setenv rootlabel rootfs_a
fi

echo "== stage2 boot.scr: BOOT_ORDER=[${BOOT_ORDER}] -> slot ${rauc_slot} (virtio 0:${rootpart}, ${rootlabel}) =="

if load virtio 0:${rootpart} ${kernel_addr_r} /boot/Image; then
    # rauc.slot= tells RAUC which slot is running (Stage 3).
    setenv bootargs "console=ttyAMA0,115200 earlycon=pl011,0x9000000 root=PARTLABEL=${rootlabel} rootfstype=ext4 rootwait rw rauc.slot=${rauc_slot} ${extra_bootargs}"
    booti ${kernel_addr_r} - ${fdtcontroladdr}
fi
echo "== stage2 boot.scr: no kernel in slot ${rauc_slot} =="
