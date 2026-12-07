#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Swaps the in-tree rtw89 modules for our patched/debugfs build, or restores
# the stock distro modules cleanly.
#
# Safety:
#   - Stock modules are moved to <WORK_DIR>/orig-backup/ (never deleted).
#   - Automatically detects .ko.zst, .ko.xz, or uncompressed .ko stock modules.
#   - Checks Secure Boot / module signatures before touching loaded modules.
#   - Refuses Linux >= 7.3 unless --force is passed (mainline v7.3+ already
#     includes the RTL8852C TDMA/slot encodings).
#   - Any failure writes swap-failure.log and rolls back automatically.
#   - Ignores SIGHUP during unload/reload so an SSH-over-Wi-Fi drop does not
#     abort recovery.
#
# Usage:
#   sudo bash swap-modules.sh [--force] [SRC_DIR [WORK_DIR]]
#   sudo bash swap-modules.sh --restore [WORK_DIR]
set -u
KVER=$(uname -r)
KBASE=${KVER%%-*}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
MODDIR="/lib/modules/$KVER/kernel/drivers/net/wireless/realtek/rtw89"
MODS=(rtw89_core rtw89_pci rtw89_8852c rtw89_8852ce)

RESTORE=0
FORCE=0
while [ $# -gt 0 ]; do
    case $1 in
        --restore) RESTORE=1; shift ;;
        --force)   FORCE=1; shift ;;
        -h|--help)
            sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        --) shift; break ;;
        -*) echo "[FAIL] unknown option: $1" >&2; exit 2 ;;
        *)  break ;;
    esac
done

if [ "$RESTORE" -eq 1 ]; then
    WORK=${1:-$SCRIPT_DIR}
    SRC=""
else
    WORK=${2:-$SCRIPT_DIR}
    SRC=${1:-$WORK/rtw89-src}
fi
BACKUP="$WORK/orig-backup"
FAILLOG="$WORK/swap-failure.log"

ok() { echo "[OK] $*"; }
fail() { echo "[FAIL] $*"; }

detect_iface() {
    local netdrv ifc
    for netdrv in /sys/class/net/*/device/driver; do
        [ -L "$netdrv" ] || continue
        case $(basename "$(readlink -f "$netdrv" 2>/dev/null || true)") in
            rtw89*)
                ifc=${netdrv#/sys/class/net/}
                echo "${ifc%%/*}"
                return 0
                ;;
        esac
    done
    iw dev 2>/dev/null | awk '$1 == "Interface" { print $2; exit }'
}

stock_mod_file() {   # $1 = module name -> path to stock file in $MODDIR (any compression) or ""
    local m=$1 ext
    for ext in .ko.zst .ko.xz .ko; do
        [ -f "$MODDIR/${m}${ext}" ] && { echo "$MODDIR/${m}${ext}"; return 0; }
    done
    return 1
}

backup_mod_file() {   # $1 = module name -> path in $BACKUP or ""
    local m=$1 ext
    for ext in .ko.zst .ko.xz .ko; do
        [ -f "$BACKUP/${m}${ext}" ] && { echo "$BACKUP/${m}${ext}"; return 0; }
    done
    return 1
}

find_debugfs() {
    local p
    for p in /sys/kernel/debug/ieee80211/phy*/rtw89; do
        [ -d "$p" ] && { echo "$p"; return 0; }
    done
    [ -d /sys/kernel/debug/rtw89 ] && { echo "/sys/kernel/debug/rtw89"; return 0; }
    return 1
}

verify_iface() {
    local ifc
    ifc=$(detect_iface)
    [ -n "$ifc" ] && ip link show "$ifc" >/dev/null 2>&1
}

diag() {
    {
        echo "=== swap diagnostics $(date) ==="
        echo "--- lsmod rtw89:"
        lsmod | grep rtw89 2>&1 || true
        echo "--- modinfo -n:"
        for m in "${MODS[@]}"; do modinfo -n "$m" 2>&1 || true; done
        echo "--- Secure Boot / Lockdown:"
        if command -v mokutil >/dev/null 2>&1; then mokutil --sb-state 2>&1 || true; fi
        cat /sys/kernel/security/lockdown 2>/dev/null || true
        echo "--- /sys/kernel/debug top level:"
        ls -la /sys/kernel/debug/ 2>&1 || true
        echo "--- kernel log tail:"
        dmesg | grep -iE 'rtw89|debugfs|wlan|signature|lockdown' | tail -80 2>&1 || true
        echo "--- driver binding:"
        local ifc
        ifc=$(detect_iface)
        if [ -n "$ifc" ]; then readlink -f "/sys/class/net/$ifc/device/driver" 2>&1 || true; fi
        for m in /sys/module/*; do
            case ${m##*/} in *rtw89*|*mac80211*) echo "${m##*/}" ;; esac
        done
    } > "$FAILLOG"
    echo "[*] diagnostics written to $FAILLOG"
}

unload_all() {
    local i m
    local -a left
    modprobe -r "${MODS[3]}" "${MODS[2]}" "${MODS[1]}" "${MODS[0]}" 2>/dev/null || true
    for i in $(seq 1 10); do
        left=()
        for m in "${MODS[@]}"; do
            lsmod | grep -q "^$m " && left+=("$m")
        done
        [ "${#left[@]}" -eq 0 ] && return 0
        modprobe -r "${left[@]}" 2>/dev/null || true
        sleep 1
    done
    left=()
    for m in "${MODS[@]}"; do
        lsmod | grep -q "^$m " && left+=("$m")
    done
    [ "${#left[@]}" -eq 0 ]
}

rollback() {
    local m bf
    echo "[*] ROLLING BACK to original modules ..."
    for m in "${MODS[@]}"; do
        rm -f "$MODDIR/$m.ko"
        bf=$(backup_mod_file "$m" || true)
        [ -n "$bf" ] && cp "$bf" "$MODDIR/$(basename "$bf")"
    done
    depmod -a "$KVER"
    unload_all || true
    modprobe rtw89_8852ce
    sleep 5
    if verify_iface; then
        ok "original driver restored, WiFi is back"
    else
        fail "original driver also failed -- plug Ethernet, then: sudo depmod -a $KVER && sudo modprobe rtw89_8852ce (or reboot)"
    fi
}

[ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
if [ -L "$WORK" ] || [ -L "$BACKUP" ]; then echo "[FAIL] refusing symlinked WORK/BACKUP dir"; exit 1; fi
if [ "$RESTORE" -eq 0 ]; then
    if [ "$(printf '7.3\n%s\n' "$KBASE" | sort -V | head -n1)" = "7.3" ] && [ "$FORCE" -ne 1 ]; then
        echo "[FAIL] kernel $KVER >= 7.3 already includes RTL8852C TDMA/slot encodings;"
        echo "       only patch 0006 is relevant upstream. Re-run with --force to override."
        exit 1
    fi
    for m in "${MODS[@]}"; do
        [ -f "$SRC/$m.ko" ] || { echo "built module missing: $SRC/$m.ko"; exit 1; }
    done
    # Pre-flight Secure Boot check
    if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'; then
        if [ -z "$(modinfo -F sig_id "$SRC/rtw89_core.ko" 2>/dev/null)" ]; then
            echo "[FAIL] UEFI Secure Boot is enabled and $SRC/rtw89_core.ko is unsigned."
            echo "       Sign the built .ko files with an enrolled MOK key (scripts/sign-file)"
            echo "       or use DKMS (see dkms/README.md) before swapping modules."
            exit 1
        fi
    fi
fi

mkdir -p "$BACKUP" || exit 1
trap '' HUP

if [ "$RESTORE" -eq 1 ]; then
    for m in "${MODS[@]}"; do
        bf=$(backup_mod_file "$m" || true)
        [ -n "$bf" ] || { echo "[FAIL] stock backup for $m missing in $BACKUP"; exit 1; }
    done
    if ! unload_all; then
        echo "[FAIL] modules refused to unload"
        diag
        exit 1
    fi
    rollback
    exit 0
fi

# Detect current state: if backup already holds all 4 stock modules, our build
# was installed previously (even if stock modules were uncompressed .ko).
BACKUP_COMPLETE=true
for m in "${MODS[@]}"; do
    backup_mod_file "$m" >/dev/null 2>&1 || BACKUP_COMPLETE=false
done

if $BACKUP_COMPLETE && [ -f "$MODDIR/rtw89_core.ko" ]; then
    CHANGED=""
    for m in "${MODS[@]}"; do
        cmp -s "$SRC/$m.ko" "$MODDIR/$m.ko" || CHANGED="$CHANGED $m"
    done
    if [ -n "$CHANGED" ]; then
        echo "[*] Our build is installed; installing the new build from $SRC:$CHANGED"
        for m in "${MODS[@]}"; do
            cp "$SRC/$m.ko" "$MODDIR/$m.ko" || { diag; rollback; exit 1; }
        done
        depmod -a "$KVER" || { diag; rollback; exit 1; }
    else
        echo "[*] Our build is already installed and identical -- reloading modules."
    fi
else
    echo "[*] Backing up stock modules to $BACKUP and installing our build ..."
    for m in "${MODS[@]}"; do
        sf=$(stock_mod_file "$m" || true)
        [ -n "$sf" ] || { echo "unexpected: stock module for $m missing in $MODDIR"; exit 1; }
    done
    for m in "${MODS[@]}"; do
        sf=$(stock_mod_file "$m")
        mv "$sf" "$BACKUP/" || { echo "backup move failed, nothing swapped"; exit 1; }
    done
    for m in "${MODS[@]}"; do
        cp "$SRC/$m.ko" "$MODDIR/$m.ko" || { diag; rollback; exit 1; }
    done
    depmod -a "$KVER" || { diag; rollback; exit 1; }
fi

if command -v lsinitramfs >/dev/null 2>&1 && [ -r "/boot/initrd.img-$KVER" ]; then
    if lsinitramfs "/boot/initrd.img-$KVER" 2>/dev/null | grep -q 'rtw89'; then
        echo "[WARN] /boot/initrd.img-$KVER embeds rtw89 modules; early boot may load stock modules unless initramfs is updated."
    fi
fi

echo "[*] Unloading current driver (all four modules) ..."
if ! unload_all; then
    echo "[FAIL] modules refused to unload -- current holders:"
    lsmod | grep -E 'rtw89|mac80211|cfg80211' | sed 's/^/    /'
    diag
    rollback
    exit 1
fi
ok "all rtw89 modules unloaded"

echo "[*] Loading rtw89 build ..."
CREATED0=$(journalctl -k -b --no-pager 2>/dev/null | grep -c 'rtw89: debugfs dir created' || true)
modprobe rtw89_8852ce || { diag; rollback; exit 1; }

echo "[*] LOADED-MODULE IDENTITIES:"
for m in "${MODS[@]}"; do
    echo "    $m: $(cat "/sys/module/$m/version" 2>/dev/null || echo 'no sysfs version')"
done
grep -E '^rtw89' /proc/modules | sed 's/^/    /'

for m in "${MODS[@]}"; do
    RESOLVED=$(modinfo -n "$m" 2>/dev/null || true)
    echo "[*] depmod resolves $m to: $RESOLVED"
    case "$RESOLVED" in
        "$MODDIR/$m.ko") ;;
        *) fail "depmod did not resolve $m to $MODDIR/$m.ko ($RESOLVED)"
           diag; rollback; exit 1 ;;
    esac
done
ok "all four modules resolve to the installed build"

for i in $(seq 1 20); do
    if verify_iface; then
        ok "$(detect_iface) is up"
        break
    fi
    [ "$i" -eq 20 ] && { diag; rollback; fail "interface never came up"; exit 1; }
    sleep 1
done

# A debugfs dir left behind by an earlier build (patch 0001 without 0004
# never removed it) satisfies a plain existence check, but every read of
# it oopses. Require that THIS load created the dir (or wiphy debugfs exists).
journalctl --sync 2>/dev/null || true
CREATED1=$(journalctl -k -b --no-pager 2>/dev/null | grep -c 'rtw89: debugfs dir created' || true)
DBG=$(find_debugfs || true)
if [ "$CREATED1" -le "$CREATED0" ] && [[ "$DBG" != /sys/kernel/debug/ieee80211/* ]]; then
    fail "this load did not create /sys/kernel/debug/rtw89"
    echo "    A stale dir from an earlier module blocks it and must NOT be read (reads oops)."
    echo "    The new driver is installed and Wi-Fi works; reboot to get a clean debugfs tree."
    exit 2
fi
if [ -n "$DBG" ]; then
    ok "debugfs tree found at: $DBG"
    ls -la "$DBG"
    echo "[*] SUCCESS -- patched rtw89 driver with coex instrumentation is running."
    exit 0
else
    fail "driver is up but the debugfs tree is missing -- instrumentation did not appear"
    diag
    rollback
    exit 1
fi
