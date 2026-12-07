#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# coex-diag.sh — safe, read-only coexistence diagnostic & verification collector.
#
# Checks kernel applicability (< 7.3 vs >= 7.3), Secure Boot state, PCI/USB
# hardware IDs, loaded rtw89 module paths/versions/parameters, firmware version,
# safe btc_info debugfs readback (refusing stale pre-0004 root debugfs dirs),
# bt-afh-guard service status, and PipeWire AAC plugin availability.
#
# Output is scrubbed by scripts/sanitize-telemetry.py unless --no-scrub is given.
#
# Usage:
#   sudo bash scripts/coex-diag.sh [-o OUTFILE] [--no-scrub]
#   bash scripts/coex-diag.sh --help
set -u

SCRUB=1
OUTFILE=""
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

usage() {
    cat <<'EOF'
Usage: coex-diag.sh [-o OUTFILE] [--no-scrub] [-h|--help]

Safe, read-only diagnostic collector for RTL8852CE Wi-Fi/BT coexistence.
Run with sudo to include btc_info debugfs telemetry and bt-afh-guard --status.

Options:
  -o OUTFILE   Write report to OUTFILE (and print summary path)
  --no-scrub   Keep raw MACs, SSIDs, hostnames, and LAN IPs (private debug only)
  -h, --help   Show this help text and exit
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        -h|--help)
            usage
            exit 0
            ;;
        --no-scrub)
            SCRUB=0
            shift
            ;;
        -o)
            [ $# -ge 2 ] || { echo "[FAIL] -o requires a path" >&2; exit 2; }
            OUTFILE=$2
            shift 2
            ;;
        *)
            echo "[FAIL] unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

KVER=$(uname -r)
KBASE=${KVER%%-*}

kernel_ge_73() {
    local smallest
    smallest=$(printf '7.3\n%s\n' "$1" | sort -V | head -n1)
    [ "$smallest" = "7.3" ]
}

safe_btc_info_path() {
    local p
    for p in /sys/kernel/debug/ieee80211/phy*/rtw89/btc_info; do
        [ -r "$p" ] && { echo "$p"; return 0; }
    done
    if [ -r /sys/kernel/debug/rtw89/btc_info ]; then
        local lastdbg
        lastdbg=$(journalctl -k -b --no-pager 2>/dev/null \
            | grep -E 'rtw89: debugfs dir created|failed to create debugfs dir' | tail -1 || true)
        case $lastdbg in
            *"dir created"*) echo "/sys/kernel/debug/rtw89/btc_info"; return 0 ;;
            *) echo "STALE_UNSAFE"; return 1 ;;
        esac
    fi
    return 1
}

collect_report() {
    echo "=== RTL8852CE Coexistence Diagnostics ==="
    echo "Timestamp: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "Kernel:    $KVER"
    if kernel_ge_73 "$KBASE"; then
        echo "Kernel Verdict: >= 7.3 (mainline carries RTL8852C .fcxtdma=4/.fcxslots=2 for 0.27.97+; only patch 0006 idle policy RFC applies)"
    else
        echo "Kernel Verdict: < 7.3 (stock rtw89 sends v3 TDMA encoding refused by FW; needs patches 0005+0006 or kernel >= 7.3)"
    fi

    if [ -r /etc/os-release ]; then
        echo "Distro:    $(awk -F= '/^PRETTY_NAME=/{gsub(/"/, "", $2); print $2; exit}' /etc/os-release)"
    fi

    if command -v mokutil >/dev/null 2>&1; then
        echo "SecureBoot: $(mokutil --sb-state 2>&1 | tr '\n' ' ')"
    elif [ -r /sys/kernel/security/lockdown ]; then
        echo "Lockdown:  $(cat /sys/kernel/security/lockdown 2>/dev/null)"
    fi

    echo
    echo "=== Hardware IDs ==="
    if command -v lspci >/dev/null 2>&1; then
        lspci -nnk | grep -A3 -iE '10ec:c852|realtek.*wireless|network controller' || echo "no matching PCIe wireless controller"
    else
        echo "lspci not installed"
    fi
    if command -v lsusb >/dev/null 2>&1; then
        lsusb | grep -iE '0489:e122|realtek|bluetooth|foxconn' || echo "no matching USB BT ID in brief filter"
    fi

    echo
    echo "=== Loaded rtw89 Modules & Parameters ==="
    for m in rtw89_core rtw89_pci rtw89_8852c rtw89_8852ce; do
        local path ver
        path=$(modinfo -n "$m" 2>/dev/null || echo "missing")
        ver=$(cat "/sys/module/$m/version" 2>/dev/null || echo "stock/unstamped")
        echo "  $m: version=$ver path=$path"
    done
    if [ -d /sys/module/rtw89_core/parameters ]; then
        echo "  parameters:"
        for p in /sys/module/rtw89_core/parameters/*; do
            [ -r "$p" ] && echo "    ${p##*/}=$(cat "$p" 2>/dev/null || echo '?')"
        done
    fi

    echo
    echo "=== Firmware & Override Status ==="
    journalctl -k -b --no-pager 2>/dev/null | grep -iE 'rtw89.*loaded firmware|Firmware version' | tail -5 || true
    ls -la /lib/firmware/updates/rtw89/ 2>/dev/null || echo "  no /lib/firmware/updates/rtw89/ overrides"

    echo
    echo "=== Wi-Fi Link & Power Save ==="
    if command -v iw >/dev/null 2>&1; then
        local ifc
        for ifc in $(iw dev 2>/dev/null | awk '$1 == "Interface" { print $2 }'); do
            echo "--- $ifc ---"
            iw dev "$ifc" link 2>&1 || true
            iw dev "$ifc" get power_save 2>&1 || true
        done
    fi

    echo
    echo "=== Coexistence Debugfs (btc_info) ==="
    if [ "$(id -u)" -ne 0 ]; then
        echo "  skipped: run with sudo to read debugfs btc_info"
    else
        local btc_path
        btc_path=$(safe_btc_info_path) || true
        if [ "$btc_path" = "STALE_UNSAFE" ]; then
            echo "  REFUSED: /sys/kernel/debug/rtw89/btc_info belongs to an unloaded pre-0004 module; reboot before reading"
        elif [ -n "$btc_path" ]; then
            echo "  source: $btc_path"
            grep -E '\[FW/DRV\]|\[coex_version\]|\[sub_module\]|\[hw_info\]|\[status\]|\[tdma_policy\]|\[error\]|\[summary\]|\[dm_steps\]' "$btc_path" | head -n 30 || true
        else
            echo "  not exposed (CONFIG_CFG80211_DEBUGFS disabled and patch 0001 not active)"
        fi
    fi

    echo
    echo "=== Userspace AFH Guard & PipeWire AAC ==="
    if command -v systemctl >/dev/null 2>&1; then
        echo "  bt-afh-guard.service: $(systemctl is-active bt-afh-guard.service 2>/dev/null || echo inactive)"
    fi
    if [ "$(id -u)" -eq 0 ] && [ -x "$REPO/scripts/bt-afh-guard" ]; then
        bash "$REPO/scripts/bt-afh-guard" --status 2>&1 || true
    fi
    find /usr/lib /usr/lib64 -path '*spa-0.2/bluez5/libspa-codec-bluez5-aac.so' 2>/dev/null || echo "  PipeWire AAC SPA plugin not found"
}

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
collect_report > "$TMP"

if [ "$SCRUB" -eq 1 ] && [ -f "$REPO/scripts/sanitize-telemetry.py" ] && command -v python3 >/dev/null 2>&1; then
    python3 "$REPO/scripts/sanitize-telemetry.py" "$TMP" > "${TMP}.clean" && mv "${TMP}.clean" "$TMP"
fi

if [ -n "$OUTFILE" ]; then
    cp "$TMP" "$OUTFILE"
    if [ -n "${SUDO_USER:-}" ]; then chown "$SUDO_USER": "$OUTFILE" 2>/dev/null || true; fi
    echo "[*] diagnostic report written to $OUTFILE"
else
    cat "$TMP"
fi
