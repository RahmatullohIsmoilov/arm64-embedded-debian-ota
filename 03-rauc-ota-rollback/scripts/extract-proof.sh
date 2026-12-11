#!/usr/bin/env bash
# Condense the full serial log of `make test` into the rollback proof: U-Boot's
# slot decisions, the RAUC install results, the failures, and where it landed.
# Usage: extract-proof.sh logs/ota-serial.log > logs/rollback-proof.log
set -euo pipefail
log=${1:?serial log}

echo "# Rollback proof, extracted from $(basename "$log") ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
echo "# Lines: test phases (###), checks (ok/FAIL), U-Boot RAUC decisions (== RAUC),"
echo "# installs, kernel cmdline slot, the injected failures (OTA-DEMO), panics, reboots."
echo
# strip ANSI colours and CRs, then keep only the lines that tell the story
sed -e 's/\x1b\[[0-9;:]*[A-Za-z]//g' -e 's/\r//g' "$log" | grep -aE \
  -e '^### ' -e '^ok ' -e '^FAIL' -e '^PASS' \
  -e '== RAUC' \
  -e 'Installing .*(succeeded|failed)' -e 'installed .* into slot' \
  -e 'Kernel command line:' \
  -e 'OTA-DEMO' -e 'Kernel panic' -e 'Rebooting in' \
  -e 'ota-health-check' -e 'Failed to start.*(ota-demo|rauc-mark-good)' \
  -e 'reboot: Restarting' \
  | sed -E 's/^\[ *[0-9.]+\] //'
