# Top-level entry point: test each stage on its own, or everything in order.
# CI (.github/workflows/ci-qemu-test.yml) calls these same targets.
#
#   make deps          host packages for all stages (sudo)
#   make test-stage1   U-Boot + kernel: boot chain, env persistence + bootcount
#   make test-stage2   Debian A/B image: slot A boot, U-Boot <-> Linux env
#   make test-stage3   RAUC OTA: A->B update, broken + unhealthy updates roll back
#   make test-stage4   static checks (lint) + headless boot smoke test
#   make test          all of the above, in dependency order (same as CI)
#
# Each stage builds what it needs (Stage 2 uses Stage 1's kernel, Stage 3 uses
# Stage 2's recipe, Stage 4 boots Stage 3's image), so any target works on a
# fresh clone. Variables pass through, e.g.:
#   make test SMOKE_TIMEOUT=300      (slow VM)
#   make test-stage2 KCONFIG=defconfig

S1 := 01-uboot-kernel-bsp
S2 := 02-debos-ab-image
S3 := 03-rauc-ota-rollback
S4 := 04-ci-qemu-validation

SMOKE_TIMEOUT ?= 90

.PHONY: help deps test test-stage1 test-stage2 test-stage3 test-stage4 lint smoke clean
help:
	@sed -n '/^#/!q; s/^# \{0,1\}//p' $(firstword $(MAKEFILE_LIST))

deps:
	$(MAKE) -C $(S1) deps
	$(MAKE) -C $(S3) deps
	$(MAKE) -C $(S4) deps

test-stage1:
	$(MAKE) -C $(S1) all test
	@echo ">>> STAGE 1 PASSED"

test-stage2:
	$(MAKE) -C $(S2) test
	@echo ">>> STAGE 2 PASSED"

test-stage3:
	$(MAKE) -C $(S3) keys all test-all
	@echo ">>> STAGE 3 PASSED"

lint:
	$(MAKE) -C $(S4) lint

smoke:
	$(MAKE) -C $(S3) keys image
	$(MAKE) -C $(S4) smoke SMOKE_TIMEOUT=$(SMOKE_TIMEOUT)

test-stage4: lint smoke
	@echo ">>> STAGE 4 PASSED"

# Order: lint first (seconds, catches broken edits), then the stages in
# dependency order, with the boot smoke test before the long OTA test.
test:
	$(MAKE) lint
	$(MAKE) test-stage1
	$(MAKE) test-stage2
	$(MAKE) smoke
	@echo ">>> STAGE 4 PASSED (lint + headless boot within $(SMOKE_TIMEOUT) s)"
	$(MAKE) test-stage3
	@echo
	@echo "================================================================"
	@echo " ALL 4 STAGES PASSED"
	@echo "   stage 1  U-Boot + kernel: boot chain, env persistence, bootcount"
	@echo "   stage 2  Debian A/B image: slot A boot, U-Boot <-> Linux env"
	@echo "   stage 3  RAUC OTA: A->B update, broken + unhealthy updates roll back"
	@echo "   stage 4  lint + headless boot to login within $(SMOKE_TIMEOUT) s"
	@echo "================================================================"

clean:
	$(MAKE) -C $(S1) clean
	$(MAKE) -C $(S2) clean
	$(MAKE) -C $(S3) clean
	$(MAKE) -C $(S4) clean
