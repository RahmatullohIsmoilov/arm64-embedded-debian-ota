# Stage 3 — RAUC A/B OTA updates with automatic rollback.
#
#   make deps       host tools: rauc (bundle signing), squashfs-tools, openssl
#   make keys       development CA + signing key in pki/ (git-ignored)
#   make image      build/debian-arm64-ota.img: Stage 2 recipe + RAUC config,
#                   mark-good service, watchdog, and the RAUC boot.scr
#   make bundles    signed update-v2 / update-broken-init / update-unhealthy
#   make run        boot it; bundles are on a second disk (LABEL=updates)
#   make test       A -> B good update, then broken update -> automatic rollback
#   make test-all   ... plus the "unhealthy systemd" rollback case
#
# Everything Stage 2 offers (SUITE, MIRROR, KCONFIG, DEBOS_MODE) passes through.

SHELL         := /bin/bash
.SHELLFLAGS   := -eu -o pipefail -c

TOP           := $(CURDIR)
STAGE1        := $(abspath $(TOP)/../01-uboot-kernel-bsp)
STAGE2        := $(abspath $(TOP)/../02-debos-ab-image)
BUILD         := $(TOP)/build
PKI           := $(TOP)/pki
SCRIPTS       := $(TOP)/scripts

# Single source of truth: the compatible string in system.conf.
COMPATIBLE    := $(shell sed -n 's/^compatible=//p' $(TOP)/rootfs-overlay/etc/rauc/system.conf)
BASE_VERSION  := 1.0.0

IMAGE_NAME    := debian-arm64-ota.img
IMAGE         := $(BUILD)/$(IMAGE_NAME)
OVERLAY       := $(BUILD)/overlay
OVERLAY_STAMP := $(BUILD)/overlay.stamp
BUNDLE_DIR    := $(BUILD)/bundles
BUNDLES_STAMP := $(BUNDLE_DIR)/.stamp
UPDATES_DISK  := $(BUILD)/updates.ext4
FLASH1        := $(BUILD)/flash1.img
UBOOT_FLASH0  := $(STAGE1)/out/flash0.img

OVERLAY_SRC   := $(shell find $(TOP)/rootfs-overlay -type f)

export QEMU_ARGS := \
	-machine virt,secure=off,virtualization=off \
	-cpu cortex-a57 -smp 2 -m 1024 \
	-drive if=pflash,format=raw,index=0,readonly=on,file=$(UBOOT_FLASH0) \
	-drive if=pflash,format=raw,index=1,file=$(FLASH1) \
	-device virtio-blk-device,drive=disk0 \
	-drive if=none,format=raw,id=updates,file=$(UPDATES_DISK),readonly=on \
	-device virtio-blk-pci,drive=updates \
	-device i6300esb \
	-netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 \
	-device virtio-net-device,netdev=net0

DISK_RW       := -drive if=none,format=raw,id=disk0,file=$(IMAGE)
DISK_SNAPSHOT := -drive if=none,format=raw,id=disk0,file=$(IMAGE),snapshot=on

.PHONY: all deps keys overlay image bundles updates-disk run ssh test test-all \
        reset-env clean FORCE
all: bundles updates-disk

deps:
	$(MAKE) -C $(STAGE2) deps
	sudo apt-get install -y rauc squashfs-tools openssl e2fsprogs python3

# ------------------------------------------------------------ keys
keys: $(PKI)/signing.cert.pem
$(PKI)/ca.cert.pem $(PKI)/signing.cert.pem $(PKI)/signing.key.pem:
	$(SCRIPTS)/gen-dev-keys.sh $(PKI)

# ------------------------------------------------------------ overlay
# Files layered onto the Stage 2 rootfs (debos overlay, origin: artifacts).
# Deliberately not depending on this Makefile: editing a test recipe must not
# force a 15-minute image rebuild. After changing BASE_VERSION, run `make clean`.
overlay: $(OVERLAY_STAMP)
$(OVERLAY_STAMP): $(OVERLAY_SRC) $(TOP)/boot.cmd $(PKI)/ca.cert.pem
	rm -rf $(OVERLAY) && mkdir -p $(OVERLAY)
	cp -a $(TOP)/rootfs-overlay/. $(OVERLAY)/
	install -m 644 $(PKI)/ca.cert.pem $(OVERLAY)/etc/rauc/ca.cert.pem
	echo "$(BASE_VERSION)" > $(OVERLAY)/etc/ota-version
	mkdir -p $(OVERLAY)/data/rauc $(OVERLAY)/uboot
	mkimage -A arm64 -O linux -T script -C none -n "stage3 RAUC A/B boot script" \
	    -d $(TOP)/boot.cmd $(OVERLAY)/uboot/boot.scr
	touch $@

# ------------------------------------------------------------ image
# Stage 2's recipe + Makefile do the build; this stage only adds the overlay.
image: $(IMAGE)
$(IMAGE): $(OVERLAY_STAMP) FORCE
	$(MAKE) -C $(STAGE2) image BUILD=$(BUILD) IMAGE_NAME=$(IMAGE_NAME) \
	    IMAGE_EXTRA_DEPS="$(OVERLAY_STAMP)" \
	    DEBOS_EXTRA="-t extra_overlay:overlay -t extra_enable:rauc-mark-good.service"

# ------------------------------------------------------------ bundles
bundles: $(BUNDLES_STAMP)
$(BUNDLES_STAMP): $(IMAGE) $(SCRIPTS)/make-bundles.sh $(PKI)/signing.cert.pem
	$(SCRIPTS)/make-bundles.sh $(IMAGE) $(BUNDLE_DIR) $(PKI) "$(COMPATIBLE)"
	touch $@

# Bundles go to the VM on a small read-only ext4 disk (like a USB stick).
# mke2fs -d fills it from a directory without root or loop mounts.
updates-disk: $(UPDATES_DISK)
$(UPDATES_DISK): $(BUNDLES_STAMP)
	rm -f $@
	size=$$(( $$(du -sm $(BUNDLE_DIR) | cut -f1) + 64 )); \
	mke2fs -q -t ext4 -L updates -E root_owner=0:0 -d $(BUNDLE_DIR) $@ $${size}M

# ------------------------------------------------------------ run / test
$(FLASH1):
	mkdir -p $(BUILD)
	head -c 64M /dev/zero | tr '\000' '\377' >$@

reset-env:
	rm -f $(FLASH1) && $(MAKE) $(FLASH1)

run: $(UPDATES_DISK) $(FLASH1)
	@echo ">> In the VM: mount /dev/disk/by-label/updates /mnt && rauc install /mnt/update-v2.raucb"
	qemu-system-aarch64 $(QEMU_ARGS) $(DISK_RW) -nographic

ssh:
	ssh -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1

# Tests start from an erased env and a pristine (snapshot) disk every time.
test: $(UPDATES_DISK)
	$(MAKE) reset-env
	mkdir -p $(TOP)/logs
	@# Strip systemd's cursor-position query (ESC[6n) so your terminal doesn't answer
	@# it after QEMU exits (the stray ';1R;80R' input + bash syntax error).
	QEMU_ARGS="$(QEMU_ARGS) $(DISK_SNAPSHOT)" $(SCRIPTS)/test-ota.exp $(TOP)/logs/ota-serial.log \
	    | sed -u 's/\x1b\[6n//g'
	$(SCRIPTS)/extract-proof.sh $(TOP)/logs/ota-serial.log > $(TOP)/logs/rollback-proof.log
	@echo ">> rollback proof: logs/rollback-proof.log"

test-all:
	TEST_UNHEALTHY=1 $(MAKE) test

clean:
	sudo rm -rf $(BUILD) $(TOP)/.debos-*
