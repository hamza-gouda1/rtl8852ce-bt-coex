#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# wifi-fw-override.sh - run an upstream linux-firmware rtw8852c_fw-2.bin
# instead of the distro's, without touching the distro package.
#
# The kernel firmware loader searches /lib/firmware/updates/ before
# /lib/firmware/, so a blob placed there wins and survives package
# upgrades; removing it restores the distro blob. The image header's
# version bytes (offset 4..7: major.minor.sub.idx) are printed before
# installing so the running version can be checked against btc_info.
#
# Usage:
#   sudo bash scripts/wifi-fw-override.sh install <rtw8852c_fw-2.bin>
#   sudo bash scripts/wifi-fw-override.sh remove
#   bash scripts/wifi-fw-override.sh show <rtw8852c_fw-2.bin>   (no root)
# Then reload the driver (scripts/swap-modules.sh with the same arguments
# as the installed build, or reboot) and check dmesg "Firmware version".
set -u
DEST=/lib/firmware/updates/rtw89/rtw8852c_fw-2.bin.zst

fw_version() {   # $1 raw (uncompressed) firmware image
    python3 -I - "$1" <<'EOF'
import sys
with open(sys.argv[1], 'rb') as fh:
    b = fh.read(8)
if len(b) < 8:
    sys.exit("too short to be a firmware image")
print(f"{b[4]}.{b[5]}.{b[6]}.{b[7]}")
EOF
}

check_image() {   # refuse obvious non-images (e.g. an HTML page saved from git web)
    head -c 64 "$1" | grep -qi '<!doctype\|<html' && { echo "[FAIL] $1 is an HTML page, not firmware" >&2; exit 1; }
    [ "$(stat -c %s "$1")" -gt 1000000 ] || { echo "[FAIL] $1 is too small for an rtw8852c image" >&2; exit 1; }
}

case ${1:-} in
    show)
        [ -r "${2:-}" ] || { echo "usage: $0 show <image>" >&2; exit 2; }
        check_image "$2"; echo "$2: version $(fw_version "$2")" ;;
    install)
        [ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }
        [ -r "${2:-}" ] || { echo "usage: $0 install <image>" >&2; exit 2; }
        check_image "$2"
        echo "[*] installing $2 (version $(fw_version "$2")) as $DEST"
        mkdir -p "$(dirname "$DEST")"
        TMP=$(mktemp "$(dirname "$DEST")/.rtw8852c_fw-2.XXXXXX") || { echo "[FAIL] mktemp failed" >&2; exit 1; }
        if zstd -q -f -c "$2" > "$TMP" && mv "$TMP" "$DEST"; then
            if zstd -q -d -c "$DEST" | cmp -s - "$2"; then
                echo "[OK] installed and verified; reload the driver to use it"
            else
                echo "[FAIL] verification mismatch; removing" >&2
                rm -f "$DEST"
                exit 1
            fi
        else
            echo "[FAIL] write failed" >&2
            rm -f "$TMP"
            exit 1
        fi ;;
    remove)
        [ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }
        rm -f "$DEST" && echo "[OK] override removed; the distro blob applies after a driver reload" ;;
    *)
        echo "usage: $0 install <image> | remove | show <image>" >&2; exit 2 ;;
esac
