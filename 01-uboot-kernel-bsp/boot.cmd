# Stage 1 boot script. Compiled to boot.scr with:
#   mkimage -A arm64 -O linux -T script -C none -d boot.cmd boot.scr
# Loaded by CONFIG_BOOTCOMMAND from partition 1 of the first virtio disk.
# Load addresses come from U-Boot's qemu-arm default env:
#   kernel_addr_r=0x40400000  ramdisk_addr_r=0x44000000  scriptaddr=0x40200000

echo "== stage1 boot.scr: bootcount=${bootcount} bootlimit=${bootlimit} upgrade_available=${upgrade_available} =="

load virtio 0:1 ${ramdisk_addr_r} initramfs.cpio.gz
setenv initrd_size ${filesize}
load virtio 0:1 ${kernel_addr_r} Image

# ttyAMA0 = QEMU virt's PL011 UART; earlycon prints before the driver binds.
setenv bootargs "console=ttyAMA0,115200 earlycon=pl011,0x9000000 rdinit=/init ${extra_bootargs}"

# booti <kernel> <initrd>:<size> <fdt>. fdtcontroladdr is U-Boot's own copy of
# the device tree QEMU generated for this exact machine configuration.
booti ${kernel_addr_r} ${ramdisk_addr_r}:${initrd_size} ${fdtcontroladdr}
