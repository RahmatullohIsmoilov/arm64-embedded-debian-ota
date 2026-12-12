#!/usr/bin/env bash
# Fail if any option requested in a Kconfig fragment did not survive
# `olddefconfig` (Kconfig silently drops options whose dependencies are unmet).
# Usage: verify-config.sh <fragment> <.config>
set -euo pipefail
frag=$1 cfg=$2 bad=0

while IFS= read -r line; do
  case $line in
    CONFIG_*=*)                 want=$line ;;
    "# CONFIG_"*" is not set")  want=$line ;;
    *)                          continue ;;
  esac
  if ! grep -qxF -- "$want" "$cfg"; then
    key=$(sed -E 's/^# //; s/[= ].*//' <<<"$want")
    echo "MISSING: wanted '$want', got: $(grep -E "(^|# )${key}[= ]" "$cfg" || echo '<absent>')" >&2
    bad=1
  fi
done <"$frag"

[[ $bad -eq 0 ]] && echo "OK: all options from $(basename "$frag") present in $cfg"
exit $bad
