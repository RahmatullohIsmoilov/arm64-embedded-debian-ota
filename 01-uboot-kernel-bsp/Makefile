# Stage 1 — ARM64 boot chain on qemu-system-aarch64 -machine virt
#
#   make deps      install host packages (Ubuntu/Debian x86_64, needs sudo)
#   make all       fetch + build U-Boot, kernel, initramfs, boot disk, flash
#   make run       interactive boot (Ctrl-A X quits QEMU)
#   make test      headless checks: boot to userspace + env persistence
#
# Kernel config (default: minimal):
#   KCONFIG=minimal    allnoconfig + only what QEMU virt and the OTA stack need
#                      (~10x fewer files to compile than defconfig)
#   KCONFIG=defconfig  arm64 defconfig + OTA fragment (every ARM64 SoC driver)
# Each lives in its own out/linux-<version>-<KCONFIG>/, so switching does not
# rebuild; the result is published as out/Image-<KCONFIG>.
#
# All build output goes to out/ (out-of-tree builds); sources live in src/.

SHELL          := /bin/bash
.SHELLFLAGS    := -eu -o pipefail -c

ARCH           := arm64
CROSS_COMPILE  ?= aarch64-linux-gnu-
JOBS           ?= $(shell nproc)

UBOOT_VERSION  ?= v2026.10
# 6.18 is the current LTS kernel (kernel.org: EOL Dec 2028). Not newer:
# Linux >= 6.19 changed the dm-verity status format, which Debian 13's
# RAUC 1.13 rejects ("Unexpected dm-verity status 'V -'"; fixed in RAUC 1.15.1).
LINUX_VERSION  ?= v6.18.67
UBOOT_REPO     ?= https://github.com/u-boot/u-boot.git
# Stable tree: LTS point releases (v6.18.N) are tagged here, not in Linus' tree.
LINUX_REPO     ?= https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git

TOP            := $(CURDIR)
SRC            := $(TOP)/src
OUT            := $(TOP)/out
CFG            := $(TOP)/configs
SCRIPTS        := $(TOP)/scripts

UBOOT_SRC      := $(SRC)/u-boot
# Version in the directory names: switching LINUX_VERSION never mixes trees.
LINUX_SRC      := $(SRC)/linux-$(LINUX_VERSION)
UBOOT_OUT      := $(OUT)/u-boot
KCONFIG        ?= minimal
ifeq ($(filter $(KCONFIG),minimal defconfig),)
$(error KCONFIG must be 'minimal' or 'defconfig', got '$(KCONFIG)')
endif
LINUX_OUT      := $(OUT)/linux-$(LINUX_VERSION)-$(KCONFIG)

UBOOT_BIN      := $(UBOOT_OUT)/u-boot.bin
# U-Boot's compiled-in default environment as text. Linux installs it as
# /etc/u-boot-initial-env so fw_setenv on a never-saved env starts from the
# real defaults (incl. bootcmd) instead of writing an env with only its own vars.
UBOOT_ENV      := $(UBOOT_OUT)/u-boot-initial-env
KERNEL_BUILT   := $(LINUX_OUT)/arch/arm64/boot/Image
# Published copy with a version-independent name; Stage 2 picks it up here.
KERNEL_IMAGE   := $(OUT)/Image-$(KCONFIG)
INITRAMFS      := $(OUT)/initramfs.cpio.gz
BOOT_SCR       := $(OUT)/boot.scr
BOOT_IMG       := $(OUT)/boot-$(KCONFIG).img
FLASH0         := $(OUT)/flash0.img
FLASH1         := $(OUT)/flash1.img

# QEMU virt requires each pflash bank to be exactly 64 MiB.
FLASH_SIZE     := 64M
BOOT_IMG_SIZE  := 128M

# Shared by `make run` and the test scripts (exported for them).
export QEMU_ARGS := \
	-machine virt,secure=off,virtualization=off \
	-cpu cortex-a57 -smp 2 -m 1024 \
	-drive if=pflash,format=raw,index=0,readonly=on,file=$(FLASH0) \
	-drive if=pflash,format=raw,index=1,file=$(FLASH1) \
	-drive if=none,format=raw,id=disk0,file=$(BOOT_IMG) \
	-device virtio-blk-device,drive=disk0 \
	-netdev user,id=net0 -device virtio-net-device,netdev=net0

.PHONY: all deps fetch uboot kernel initramfs bootscr bootimg flash run test \
        test-boot test-env reset-env clean distclean

all: flash bootimg

# ---------------------------------------------------------------- host deps
deps:
	sudo apt-get update
	sudo apt-get install -y gcc-aarch64-linux-gnu qemu-system-arm u-boot-tools \
	  make bc flex bison libssl-dev libgnutls28-dev libelf-dev device-tree-compiler \
	  python3-dev python3-setuptools python3-pyelftools swig \
	  fdisk mtools dosfstools expect cpio git

# ---------------------------------------------------------------- sources
fetch: $(UBOOT_SRC)/Makefile $(LINUX_SRC)/Makefile

$(UBOOT_SRC)/Makefile:
	git clone --depth 1 -b $(UBOOT_VERSION) $(UBOOT_REPO) $(UBOOT_SRC)

$(LINUX_SRC)/Makefile:
	git clone --depth 1 -b $(LINUX_VERSION) $(LINUX_REPO) $(LINUX_SRC)

# ---------------------------------------------------------------- U-Boot
$(UBOOT_OUT)/.config: $(UBOOT_SRC)/Makefile $(CFG)/uboot-qemu-ota.fragment
	mkdir -p $(UBOOT_OUT)
	cd $(UBOOT_SRC) && ARCH=arm scripts/kconfig/merge_config.sh -m -O $(UBOOT_OUT) \
	    configs/qemu_arm64_defconfig $(CFG)/uboot-qemu-ota.fragment
	$(MAKE) -C $(UBOOT_SRC) O=$(UBOOT_OUT) CROSS_COMPILE=$(CROSS_COMPILE) olddefconfig
	$(SCRIPTS)/verify-config.sh $(CFG)/uboot-qemu-ota.fragment $@

uboot: $(UBOOT_BIN) $(UBOOT_ENV)
$(UBOOT_BIN): $(UBOOT_OUT)/.config
	$(MAKE) -C $(UBOOT_SRC) O=$(UBOOT_OUT) CROSS_COMPILE=$(CROSS_COMPILE) -j$(JOBS)

$(UBOOT_ENV): $(UBOOT_BIN)
	$(MAKE) -C $(UBOOT_SRC) O=$(UBOOT_OUT) CROSS_COMPILE=$(CROSS_COMPILE) u-boot-initial-env

# ---------------------------------------------------------------- Linux
KMAKE := $(MAKE) -C $(LINUX_SRC) O=$(LINUX_OUT) ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE)

ifeq ($(KCONFIG),minimal)
# allnoconfig with the fragments as KCONFIG_ALLCONFIG: everything not listed
# (or selected by something listed) is off.
$(LINUX_OUT)/.config: $(LINUX_SRC)/Makefile $(CFG)/linux-qemu-virt-minimal.fragment $(CFG)/linux-qemu-ota.fragment
	mkdir -p $(LINUX_OUT)
	cd $(LINUX_SRC) && ARCH=$(ARCH) CROSS_COMPILE=$(CROSS_COMPILE) scripts/kconfig/merge_config.sh -n \
	    -O $(LINUX_OUT) $(CFG)/linux-qemu-virt-minimal.fragment $(CFG)/linux-qemu-ota.fragment
	$(SCRIPTS)/verify-config.sh $(CFG)/linux-qemu-virt-minimal.fragment $@
	$(SCRIPTS)/verify-config.sh $(CFG)/linux-qemu-ota.fragment $@
else
$(LINUX_OUT)/.config: $(LINUX_SRC)/Makefile $(CFG)/linux-qemu-ota.fragment
	mkdir -p $(LINUX_OUT)
	$(KMAKE) defconfig
	cd $(LINUX_SRC) && ARCH=$(ARCH) scripts/kconfig/merge_config.sh -m -O $(LINUX_OUT) \
	    $(LINUX_OUT)/.config $(CFG)/linux-qemu-ota.fragment
	$(KMAKE) olddefconfig
	$(SCRIPTS)/verify-config.sh $(CFG)/linux-qemu-ota.fragment $@
endif

kernel: $(KERNEL_IMAGE)
$(KERNEL_BUILT): $(LINUX_OUT)/.config
	$(KMAKE) -j$(JOBS) Image

$(KERNEL_IMAGE): $(KERNEL_BUILT)
	cp $< $@

# ---------------------------------------------------------------- initramfs
# A single static /init (no busybox) that proves userspace runs, prints what
# later stages depend on, then powers the VM off so tests terminate cleanly.
initramfs: $(INITRAMFS)
$(INITRAMFS): $(TOP)/initramfs/init.c $(TOP)/initramfs/initramfs.list $(LINUX_SRC)/Makefile
	mkdir -p $(OUT)/initramfs
	$(CROSS_COMPILE)gcc -static -Os -Wall -o $(OUT)/initramfs/init $(TOP)/initramfs/init.c
	gcc -O2 -o $(OUT)/gen_init_cpio $(LINUX_SRC)/usr/gen_init_cpio.c
	cd $(OUT)/initramfs && $(OUT)/gen_init_cpio $(TOP)/initramfs/initramfs.list | gzip -9 >$@

# ---------------------------------------------------------------- boot disk
bootscr: $(BOOT_SCR)
$(BOOT_SCR): $(TOP)/boot.cmd
	mkdir -p $(OUT)
	mkimage -A arm64 -O linux -T script -C none -n "stage1 boot script" -d $< $@

# GPT disk with one FAT32 partition (1 MiB offset) holding Image, initramfs
# and boot.scr. Built without root: sfdisk on a file + mtools at an offset.
bootimg: $(BOOT_IMG)
$(BOOT_IMG): $(KERNEL_IMAGE) $(INITRAMFS) $(BOOT_SCR)
	rm -f $@ && truncate -s $(BOOT_IMG_SIZE) $@
	printf 'label: gpt\nstart=2048, type=uefi, name=boot\n' | sfdisk -q $@
	mformat -i $@@@1M -F -v BOOT ::
	mcopy -i $@@@1M $(KERNEL_IMAGE) ::Image
	mcopy -i $@@@1M $(INITRAMFS) $(BOOT_SCR) ::
	mdir -i $@@@1M ::

# ---------------------------------------------------------------- pflash
# flash0: U-Boot at offset 0 (CPU reset vector), padded to 64 MiB.
# flash1: environment bank. Created ONCE and never rebuilt by `make`, so
#         `saveenv` data survives rebuilds. `make reset-env` wipes it.
flash: $(FLASH0) $(FLASH1)
$(FLASH0): $(UBOOT_BIN)
	rm -f $@ && truncate -s $(FLASH_SIZE) $@
	dd if=$< of=$@ conv=notrunc status=none

$(FLASH1):
	mkdir -p $(OUT)
	head -c $(FLASH_SIZE) /dev/zero | tr '\000' '\377' >$@   # erased NOR reads 0xFF

reset-env:
	rm -f $(FLASH1) && $(MAKE) $(FLASH1)

# ---------------------------------------------------------------- run / test
run: all
	qemu-system-aarch64 $(QEMU_ARGS) -nographic

test: test-boot test-env

test-boot: all
	@# Start from an erased env: a previous run that failed mid-way can leave
	@# upgrade_available=1, and the bootcount then exceeds bootlimit -> altbootcmd.
	$(MAKE) --no-print-directory reset-env
	mkdir -p logs
	$(SCRIPTS)/test-boot.sh logs/boot-serial-$(KCONFIG).log

test-env: all
	@# Start from an erased env: a previous run that failed mid-way can leave
	@# upgrade_available=1, and the bootcount then exceeds bootlimit -> altbootcmd.
	$(MAKE) --no-print-directory reset-env
	mkdir -p logs
	$(SCRIPTS)/test-env.exp logs/env-persistence.log

# ---------------------------------------------------------------- cleanup
clean:
	rm -rf $(OUT)

distclean: clean
	rm -rf $(SRC)
