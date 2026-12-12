# Stage 2 — Debian ARM64 A/B disk image (debos), booted by the Stage 1 U-Boot.
#
#   make deps      host packages for debos (sudo)
#   make image     build/debian-arm64-ab.img (builds Stage 1 U-Boot/kernel if needed)
#   make run       boot it interactively (login root/root, Ctrl-A X quits)
#   make ssh       ssh into the running VM (port 2222 on the host)
#   make test      headless: boot slot A, log in, fw_printenv/fw_setenv round trip
#
# Variables: SUITE=trixie|bookworm  KCONFIG=minimal|defconfig  DEBOS_MODE=kvm|host
#            MIRROR=<Debian mirror URL> (e.g. a local apt cache or snapshot.debian.org)

SHELL         := /bin/bash
.SHELLFLAGS   := -eu -o pipefail -c

TOP           := $(CURDIR)
STAGE1        := $(abspath $(TOP)/../01-uboot-kernel-bsp)
# BUILD / IMAGE_NAME / DEBOS_EXTRA / IMAGE_EXTRA_DEPS can be overridden by a
# later stage that reuses this recipe (Stage 3 adds RAUC config this way).
BUILD         ?= $(TOP)/build
# staging is referenced by the recipe relative to this directory: never moves
STAGING       := $(TOP)/build/staging
SCRIPTS       := $(TOP)/scripts

SUITE         ?= trixie
MIRROR        ?= https://deb.debian.org/debian
KCONFIG       ?= minimal
IMAGE_NAME    ?= debian-arm64-ab.img
DEBOS_EXTRA   ?=
IMAGE_EXTRA_DEPS ?=
IMAGE         := $(BUILD)/$(IMAGE_NAME)

# Stage 1 outputs this stage consumes
UBOOT_FLASH0  := $(STAGE1)/out/flash0.img
KERNEL_IMAGE  := $(STAGE1)/out/Image-$(KCONFIG)
UBOOT_ENV     := $(STAGE1)/out/u-boot/u-boot-initial-env
# Own env bank, so Stage 1 tests and Stage 2 experiments don't share state.
FLASH1        := $(BUILD)/flash1.img

# debos normally builds inside a throwaway "fakemachine" VM, which needs a
# usable /dev/kvm. Without KVM (most VirtualBox VMs, CI containers) it runs
# directly on the host as root instead (--disable-fakemachine).
DEBOS_MODE    ?= $(shell test -w /dev/kvm && echo kvm || echo host)
ifeq ($(DEBOS_MODE),kvm)
DEBOS         := debos
else
DEBOS         := sudo --preserve-env=http_proxy,https_proxy,no_proxy debos --disable-fakemachine
endif

export QEMU_ARGS := \
	-machine virt,secure=off,virtualization=off \
	-cpu cortex-a57 -smp 2 -m 1024 \
	-drive if=pflash,format=raw,index=0,readonly=on,file=$(UBOOT_FLASH0) \
	-drive if=pflash,format=raw,index=1,file=$(FLASH1) \
	-device virtio-blk-device,drive=disk0 \
	-netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 \
	-device virtio-net-device,netdev=net0

DISK_RW       := -drive if=none,format=raw,id=disk0,file=$(IMAGE)
# Tests boot a throwaway copy-on-write view: the image on disk stays pristine.
DISK_SNAPSHOT := -drive if=none,format=raw,id=disk0,file=$(IMAGE),snapshot=on

RECIPE        := $(TOP)/debos-arm64-ab.yaml
OVERLAYS      := $(shell find $(TOP)/overlays -type f)

.PHONY: all deps check-binfmt staging image run ssh test reset-env clean FORCE
all: image

deps:
	sudo apt-get update
	sudo apt-get install -y debos qemu-user-static binfmt-support debian-archive-keyring \
	  parted u-boot-tools e2fsprogs dosfstools expect openssh-client
	@# qemu-user-static installs the ARM64 binfmt rule but it is not always
	@# active until systemd-binfmt reloads (seen as debootstrap "exit status 126").
	sudo systemctl restart systemd-binfmt
	$(MAKE) check-binfmt

# The image build runs ARM64 programs inside the chroot. That only works if the
# kernel hands ARM64 ELF files to qemu-aarch64, with the F (fix-binary) flag so
# the interpreter is usable inside the chroot.
BINFMT := /proc/sys/fs/binfmt_misc/qemu-aarch64
check-binfmt:
	@if ! grep -qx enabled $(BINFMT) 2>/dev/null || ! grep -q '^flags:.*F' $(BINFMT); then \
	  echo "ERROR: ARM64 emulation (binfmt_misc qemu-aarch64 with flag F) is not active."; \
	  echo "       Fix: sudo apt install qemu-user-static && sudo systemctl restart systemd-binfmt"; \
	  echo "       Check: cat $(BINFMT)   (want 'enabled' and 'flags: ...F')"; \
	  exit 1; fi
	@echo "OK: ARM64 binfmt handler active ($$(grep ^interpreter $(BINFMT)))"

# ------------------------------------------------------------ Stage 1 inputs
# Always ask Stage 1's Makefile; it only rebuilds what changed, and make
# re-checks the file's timestamp afterwards, so the image is rebuilt only
# when the kernel really changed.
$(KERNEL_IMAGE): FORCE
	$(MAKE) -C $(STAGE1) KCONFIG=$(KCONFIG) kernel

$(UBOOT_FLASH0): FORCE
	$(MAKE) -C $(STAGE1) flash

$(UBOOT_ENV): FORCE
	$(MAKE) -C $(STAGE1) uboot

# ------------------------------------------------------------ staging
STAGED        := $(STAGING)/rootfs/boot/Image $(STAGING)/rootfs/etc/u-boot-initial-env \
                 $(STAGING)/uboot/boot.scr
staging: $(STAGED)

$(STAGING)/rootfs/boot/Image: $(KERNEL_IMAGE)
	mkdir -p $(@D) && cp $< $@

$(STAGING)/rootfs/etc/u-boot-initial-env: $(UBOOT_ENV)
	mkdir -p $(@D) && cp $< $@

$(STAGING)/uboot/boot.scr: $(TOP)/boot.cmd
	mkdir -p $(@D)
	mkimage -A arm64 -O linux -T script -C none -n "stage2 A/B boot script" -d $< $@

# ------------------------------------------------------------ image
image: $(IMAGE)
$(IMAGE): $(RECIPE) $(OVERLAYS) $(STAGED) $(IMAGE_EXTRA_DEPS)
	@# only when actually building: running tests on an existing image needs no binfmt
	$(MAKE) --no-print-directory check-binfmt
	rm -f $@
	mkdir -p $(BUILD)
	$(DEBOS) --artifactdir=$(BUILD) --scratchsize=6G \
	    -t suite:$(SUITE) -t mirror:$(MIRROR) -t image:$(IMAGE_NAME) $(DEBOS_EXTRA) $(RECIPE)
	sudo chown $$(id -u):$$(id -g) $@ 2>/dev/null || true
	sfdisk -l $@

$(FLASH1):
	mkdir -p $(BUILD)
	head -c 64M /dev/zero | tr '\000' '\377' >$@

reset-env:
	rm -f $(FLASH1) && $(MAKE) $(FLASH1)

# ------------------------------------------------------------ run / test
run: $(IMAGE) $(FLASH1) $(UBOOT_FLASH0)
	qemu-system-aarch64 $(QEMU_ARGS) $(DISK_RW) -nographic

ssh:
	ssh -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1

test: $(IMAGE) $(FLASH1) $(UBOOT_FLASH0)
	@# Start from an erased env (markers from a failed run must not leak in).
	$(MAKE) --no-print-directory reset-env
	mkdir -p logs
	@# Strip systemd's cursor-position query (ESC[6n) so your terminal doesn't answer
	@# it after QEMU exits (the stray ';1R;80R' input + bash syntax error).
	QEMU_ARGS="$(QEMU_ARGS) $(DISK_SNAPSHOT)" $(SCRIPTS)/test-image.exp logs/test-image.log \
	    | sed -u 's/\x1b\[6n//g'

clean:
	sudo rm -rf $(BUILD) $(TOP)/.debos-*
