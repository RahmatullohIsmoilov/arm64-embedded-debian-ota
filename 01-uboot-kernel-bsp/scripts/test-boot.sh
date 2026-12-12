#!/usr/bin/env bash
# Headless cold boot: U-Boot -> boot.scr -> Linux -> /init -> poweroff.
# Passes if every milestone appears in order on the serial console and QEMU
# exits by itself (PSCI SYSTEM_OFF from /init).
# Usage: QEMU_ARGS=... test-boot.sh <logfile>      (make test-boot sets QEMU_ARGS)
set -uo pipefail
log=${1:-boot-serial.log}
: "${QEMU_ARGS:?run via 'make test-boot' or export QEMU_ARGS}"

# shellcheck disable=SC2086  # QEMU_ARGS is intentionally word-split
timeout 600 qemu-system-aarch64 $QEMU_ARGS -display none -serial stdio -monitor none \
    </dev/null | stdbuf -oL tr -d '\r' | tee "$log"   # stdbuf: show lines live, not in 4 KB bursts
rc=${PIPESTATUS[0]}

milestones=(
  "U-Boot 2026"                       # U-Boot banner from pflash0
  "stage1 boot.scr"                   # bootcmd found and sourced boot.scr
  "Starting kernel"                   # booti handed off
  "Linux version"                     # kernel banner
  "STAGE1 USERSPACE OK"               # /init ran
  "fs squashfs  OK"
  "fs overlay   OK"
  "STAGE1 POWEROFF"
)

fail=0 offset=1
for m in "${milestones[@]}"; do
  line=$(tail -n +"$offset" "$log" | grep -n -m1 -F -- "$m" | cut -d: -f1)
  if [[ -z $line ]]; then
    echo "FAIL: missing (or out of order): '$m'"; fail=1; break
  fi
  offset=$((offset + line)); echo "ok   $m"
done

[[ $rc -eq 0 ]] || { echo "FAIL: QEMU exit code $rc (124 = timeout)"; fail=1; }
[[ $fail -eq 0 ]] && echo "PASS: full boot chain verified, log in $log"
exit $fail
