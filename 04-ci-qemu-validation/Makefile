# Stage 4 — validation used by CI (.github/workflows/ci-qemu-test.yml).
#
#   make lint    static checks, no build needed (~10 s): shell scripts,
#                both boot.cmd compile, debos recipe dry-run, Kconfig fragment
#                syntax, Tcl syntax of the expect tests
#   make smoke   headless boot of the Stage 3 image with -nographic; fails if
#                the login prompt doesn't appear within SMOKE_TIMEOUT seconds,
#                or immediately on a kernel panic / U-Boot / systemd failure
#
# SMOKE_TIMEOUT defaults to 90 s (measured: 52 s on a 2-core host). Small VMs
# need more, e.g. `make smoke SMOKE_TIMEOUT=300`.

SHELL         := /bin/bash
.SHELLFLAGS   := -eu -o pipefail -c

TOP           := $(CURDIR)
ROOT          := $(abspath $(TOP)/..)
STAGE1        := $(ROOT)/01-uboot-kernel-bsp
STAGE2        := $(ROOT)/02-debos-ab-image
STAGE3        := $(ROOT)/03-rauc-ota-rollback
BUILD         := $(TOP)/build

SMOKE_TIMEOUT ?= 90
SMOKE_IMAGE   ?= $(STAGE3)/build/debian-arm64-ota.img

SHELL_SCRIPTS := $(wildcard $(ROOT)/0*/scripts/*.sh)
EXPECT_SCRIPTS:= $(wildcard $(ROOT)/0*/scripts/*.exp)
FRAGMENTS     := $(wildcard $(ROOT)/0*/configs/*.fragment)

.PHONY: lint smoke deps clean
deps:
	sudo apt-get install -y shellcheck expect u-boot-tools debos debian-archive-keyring qemu-system-arm

lint:
	@echo "== shell scripts: bash -n + shellcheck"
	for f in $(SHELL_SCRIPTS) $(ROOT)/03-rauc-ota-rollback/rootfs-overlay/usr/local/sbin/ota-health-check; do \
	    bash -n "$$f"; done
	shellcheck -S warning $(SHELL_SCRIPTS) $(ROOT)/03-rauc-ota-rollback/rootfs-overlay/usr/local/sbin/ota-health-check
	@echo "== expect/Tcl scripts: complete (balanced) syntax"
	$(TOP)/scripts/tcl-syntax.exp $(EXPECT_SCRIPTS)
	@echo "== Kconfig fragments: every line is CONFIG_X=..., '# CONFIG_X is not set', a comment or blank"
	! grep -nHvE '^(CONFIG_[A-Z0-9_]+=("[^"]*"|[ynm]|-?[0-9]+|0x[0-9a-fA-F]+)|# CONFIG_[A-Z0-9_]+ is not set|#.*|)$$' $(FRAGMENTS)
	@echo "== U-Boot boot scripts compile with mkimage"
	mkdir -p $(BUILD)
	mkimage -A arm64 -O linux -T script -C none -d $(STAGE2)/boot.cmd $(BUILD)/stage2.scr >/dev/null
	mkimage -A arm64 -O linux -T script -C none -d $(STAGE3)/boot.cmd $(BUILD)/stage3.scr >/dev/null
	@echo "== debos recipe: dry run, plain (Stage 2) and with the Stage 3 overlay hook"
	@# On failure, show debos' own error (e.g. a missing keyring) instead of just "Error 1".
	cd $(STAGE2) && debos --dry-run --disable-fakemachine debos-arm64-ab.yaml \
	    > $(BUILD)/dryrun-stage2.log 2>&1 && tail -1 $(BUILD)/dryrun-stage2.log | grep -q 'Recipe done' \
	    || { cat $(BUILD)/dryrun-stage2.log; exit 1; }
	cd $(STAGE2) && debos --dry-run --disable-fakemachine \
	    -t extra_overlay:overlay -t extra_enable:rauc-mark-good.service debos-arm64-ab.yaml \
	    > $(BUILD)/dryrun-stage3.log 2>&1 && tail -1 $(BUILD)/dryrun-stage3.log | grep -q 'Recipe done' \
	    || { cat $(BUILD)/dryrun-stage3.log; exit 1; }
	rm -rf $(STAGE2)/.debos-*
	@echo "LINT OK"

# Fresh, erased env bank for every smoke run: the first-boot path is tested.
smoke:
	test -f $(SMOKE_IMAGE) || { echo "no image: build it with 'make -C $(STAGE3) image'"; exit 1; }
	mkdir -p $(BUILD) $(TOP)/logs
	head -c 64M /dev/zero | tr '\000' '\377' > $(BUILD)/flash1.img
	$(TOP)/scripts/boot-smoke.exp $(SMOKE_TIMEOUT) $(TOP)/logs/smoke-boot.log \
	    -machine virt,secure=off,virtualization=off -cpu cortex-a57 -smp 2 -m 1024 \
	    -drive if=pflash,format=raw,index=0,readonly=on,file=$(STAGE1)/out/flash0.img \
	    -drive if=pflash,format=raw,index=1,file=$(BUILD)/flash1.img \
	    -drive if=none,format=raw,id=disk0,file=$(SMOKE_IMAGE),snapshot=on \
	    -device virtio-blk-device,drive=disk0 -device i6300esb \
	    -netdev user,id=net0 -device virtio-net-device,netdev=net0 \
	    | sed -u 's/\x1b\[6n//g'

clean:
	rm -rf $(BUILD) $(TOP)/logs
