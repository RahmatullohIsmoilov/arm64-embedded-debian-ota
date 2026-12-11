#!/usr/bin/env bash
# Build signed RAUC bundles from the rootfs_a partition of the base image.
#
#   update-v2.raucb           good update: same system, /etc/ota-version = 2.0.0
#   update-broken-init.raucb  /sbin/init replaced by a script that exits 1 ->
#                             kernel panic "Attempted to kill init" every boot
#   update-unhealthy.raucb    boots fine, but a unit in multi-user.target fails
#                             -> health check fails -> reboot every boot
#
# Both broken bundles are correctly signed and install cleanly: the failure
# only shows at boot, which is exactly what the A/B attempt counters must catch.
#
# The rootfs is edited with debugfs (e2fsprogs): no root, no loop mounts.
# In a real product each version would come from its own recipe build; here
# the variants share one build so the demo stays fast.
#
# Usage: make-bundles.sh <disk.img> <outdir> <pki-dir> <compatible>
set -euo pipefail
img=${1:?disk image} out=${2:?outdir} pki=${3:?pki dir} compatible=${4:?compatible}
work=$out/work
rm -rf "$work" && mkdir -p "$work"

# --- extract rootfs_a (GPT partition 2) --------------------------------------
read -r start size < <(sfdisk -J "$img" | python3 -c '
import json, sys
for p in json.load(sys.stdin)["partitiontable"]["partitions"]:
    if p.get("name") == "rootfs_a":
        print(p["start"], p["size"])')
[[ -n ${start:-} ]] || { echo "no rootfs_a partition in $img" >&2; exit 1; }
echo ">> extracting rootfs_a ($((size / 2048)) MiB at sector $start)"
dd if="$img" of="$work/base.ext4" bs=4M iflag=skip_bytes,count_bytes \
   skip=$((start * 512)) count=$((size * 512)) conv=sparse status=none
e2fsck -fy "$work/base.ext4" >/dev/null 2>&1 || [[ $? -le 1 ]]

# debugfs exits 0 even when a command fails, so every edit is verified by
# reading the result back (put / dbg_stat checks below).
dbg()      { debugfs -w -f "$1" "$2" >/dev/null 2>&1; }
dbg_cat()  { debugfs -R "cat $1" "$2" 2>/dev/null; }
dbg_stat() { debugfs -R "stat $1" "$2" 2>/dev/null; }

# put <ext4> <local-file> <path> <octal-mode>: replace a file, owned by root
put() {
    local fs=$1 src=$2 dst=$3 mode=$4
    cat > "$work/cmds" <<EOF
rm $dst
write $src $dst
sif $dst mode 0100$mode
sif $dst uid 0
sif $dst gid 0
EOF
    dbg "$work/cmds" "$fs"          # 'rm' of a not-yet-existing file just warns
    cmp -s <(dbg_cat "$dst" "$fs") "$src" || { echo "debugfs: failed to write $dst" >&2; exit 1; }
}

bundle() {
    local name=$1 version=$2 desc=$3 fs=$4
    echo ">> $name.raucb  (version $version: $desc)"
    e2fsck -fy "$fs" >/dev/null 2>&1 || [[ $? -le 1 ]]
    resize2fs -M "$fs" >/dev/null 2>&1        # ship the minimum; slot resize=true grows it back
    local dir=$work/$name.d
    rm -rf "$dir" && mkdir -p "$dir"
    mv "$fs" "$dir/rootfs.ext4"
    cat > "$dir/manifest.raucm" <<EOF
[update]
compatible=$compatible
version=$version
description=$desc
build=$(date -u +%Y%m%dT%H%M%SZ)

[bundle]
format=verity

[image.rootfs]
filename=rootfs.ext4
EOF
    rm -f "$out/$name.raucb"
    # zstd explicitly: mksquashfs defaults to gzip, but the device kernel only
    # has the squashfs XZ/ZSTD decompressors (mount fails: "Invalid argument").
    rauc bundle --cert="$pki/signing.cert.pem" --key="$pki/signing.key.pem" \
        --keyring="$pki/ca.cert.pem" --mksquashfs-args="-comp zstd" \
        "$dir" "$out/$name.raucb" >/dev/null
    rauc info --keyring="$pki/ca.cert.pem" "$out/$name.raucb" 2>/dev/null \
        | grep -E "^(Compatible|Version|Bundle Format)" | sed 's/^/     /'
    rm -rf "$dir"
}

new_variant() { cp --sparse=always "$work/base.ext4" "$work/$1.ext4"; echo "$work/$1.ext4"; }

# --- good update: v2 ----------------------------------------------------------
fs=$(new_variant good)
echo "2.0.0" > "$work/ota-version"
put "$fs" "$work/ota-version" /etc/ota-version 644
bundle update-v2 2.0.0 "good update" "$fs"

# --- broken: init exits -> kernel panic on every boot -------------------------
fs=$(new_variant broken-init)
echo "2.0.1-broken-init" > "$work/ota-version"
put "$fs" "$work/ota-version" /etc/ota-version 644
cat > "$work/broken-init" <<'EOF'
#!/bin/sh
echo "OTA-DEMO: this update ships a broken /sbin/init; exiting so the kernel panics"
exit 1
EOF
put "$fs" "$work/broken-init" /usr/sbin/init 755
dbg_stat /usr/sbin/init "$fs" | grep -q "Type: regular" || { echo "init not replaced" >&2; exit 1; }
bundle update-broken-init 2.0.1-broken-init "deliberately broken /sbin/init" "$fs"

# --- unhealthy: boots, but a required unit fails -> no mark-good, reboot -------
fs=$(new_variant unhealthy)
echo "2.0.2-unhealthy" > "$work/ota-version"
put "$fs" "$work/ota-version" /etc/ota-version 644
cat > "$work/ota-demo-fail.service" <<'EOF'
[Unit]
Description=OTA demo: an application that fails to start in this update

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo "OTA-DEMO: application failed to start"; exit 1'

[Install]
WantedBy=multi-user.target
EOF
put "$fs" "$work/ota-demo-fail.service" /etc/systemd/system/ota-demo-fail.service 644
echo "symlink /etc/systemd/system/multi-user.target.wants/ota-demo-fail.service /etc/systemd/system/ota-demo-fail.service" > "$work/cmds"
dbg "$work/cmds" "$fs"
dbg_stat /etc/systemd/system/multi-user.target.wants/ota-demo-fail.service "$fs" | grep -q "Type: symlink" \
    || { echo "failed to enable ota-demo-fail.service" >&2; exit 1; }
bundle update-unhealthy 2.0.2-unhealthy "application unit fails at boot" "$fs"

rm -rf "$work"
ls -lh "$out"/*.raucb
