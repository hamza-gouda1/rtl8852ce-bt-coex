#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# afh-positive-control.sh — positive control for the AFH causal claim.
#
# Deliberately tests three host AFH classifications:
#   open       - host hint: all 79 channels usable
#   restricted - the guard's mask: the Wi-Fi block avoided
#   confined   - only channels inside the Wi-Fi block usable (requires >= 20
#                channels inside the block, else the phase is refused)
#
# Uses scripts/hci-acl-capture.py (decoder-free monitor channel capture) and
# scripts/analyze-stalls.sh instead of btmon.
#
# Usage: sudo bash scripts/afh-positive-control.sh [IFACE] [HANDLE]
set -u

IFACE=${1:-$(iw dev 2>/dev/null | awk '$1 == "Interface" { iface=$2 } $1 == "type" && $2 == "managed" { print iface; exit }')}
[ -n "$IFACE" ] || IFACE=$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}')
[ -n "$IFACE" ] || { echo "no wireless interface" >&2; exit 1; }
HCI=${HCI:-hci0}
LOAD_S=30

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
cd "$REPO" || exit 1

# Reuse the daemon's verified sender and mask logic (sourced, not duplicated).
# shellcheck disable=SC1091
source "$HERE/bt-afh-guard"
hci_backend || true
[ -n "$HCI_BACKEND" ] || { echo "no verified HCI backend" >&2; exit 1; }

read -r lo hi <<<"$(wifi_block)"
[ -n "$lo" ] || { echo "no 2.4 GHz Wi-Fi link -- connect to the 2.4 GHz AP first" >&2; exit 1; }
echo "[*] Wi-Fi block: $lo-$hi MHz (from $(iw dev "$IFACE" info 2>/dev/null | grep -m1 channel))"

RESTRICTED=$(build_mask "$lo" "$hi")

# confined = only the channels inside the Wi-Fi block usable.
confined_mask() {
    local nlo=$(( lo - 2402 )) nhi=$(( hi - 2402 )) n out="" b
    (( nlo < 0 )) && nlo=0
    (( nhi > 78 )) && nhi=78
    local -a M=(0 0 0 0 0 0 0 0 0 0)
    for ((n = nlo; n <= nhi; n++)); do M[n/8]=$(( M[n/8] | (1 << (n%8)) )); done
    for b in "${M[@]}"; do out+=" $(printf '0x%02X' "$b")"; done
    echo "${out# }"
}
CONFINED=$(confined_mask)
CONF_USABLE=$(mask_usable_count "$CONFINED")
if [ "$CONF_USABLE" -lt 20 ]; then
    echo "[FAIL] confined mask invalid for this Wi-Fi block ($CONF_USABLE usable channels < 20)" >&2
    echo "       use a channel plan with >= 20 BT channels inside the block (e.g. 40 MHz on ch 5 or 11)" >&2
    exit 1
fi
echo "[*] masks: restricted=$RESTRICTED  confined=$CONFINED ($CONF_USABLE ch inside)"

HANDLE=${2:-}
[ -n "$HANDLE" ] || HANDLE=$(list_acl_handles | head -1)
[ -n "$HANDLE" ] || { echo "[FAIL] no connected ACL link -- connect the earbuds first" >&2; exit 1; }
echo "[*] measuring ACL handle $HANDLE"

GUARD_WAS_ACTIVE=0
if systemctl is-active --quiet bt-afh-guard 2>/dev/null; then
    GUARD_WAS_ACTIVE=1
    systemctl stop bt-afh-guard
    echo "[*] bt-afh-guard paused for the experiment (restarted on exit)"
fi

REL_DIR="data/positive-control-$(date +%Y%m%d-%H%M%S)"
DIR="$REPO/$REL_DIR"
mkdir -p "$DIR"

restore() {
    if [ "$GUARD_WAS_ACTIVE" -eq 1 ]; then
        systemctl start bt-afh-guard && echo "[*] bt-afh-guard restarted"
    else
        # shellcheck disable=SC2086  # the mask MUST be word-split into 10 separate hex arguments
        hci_send "$HCI" 0x03 0x003F $RESTRICTED >/dev/null && echo "[*] restricted mask restored"
    fi
    if [ -f "$REPO/scripts/sanitize-telemetry.py" ]; then
        python3 "$REPO/scripts/sanitize-telemetry.py" --in-place "$DIR" >/dev/null 2>&1 || true
    fi
    if [ -n "${SUDO_USER:-}" ]; then chown -R "$SUDO_USER": "$DIR" 2>/dev/null || true; fi
}
trap restore EXIT
trap 'exit 130' INT TERM

run_phase() {   # $1 = name, $2 = mask
    local name=$1 mask=$2
    echo
    echo "=== phase: $name ==="
    # shellcheck disable=SC2086  # the mask MUST be word-split into 10 separate hex arguments
    if ! hci_send "$HCI" 0x03 0x003F $mask >/dev/null; then
        echo "[FAIL] $name classification rejected: status ${HCI_STATUS:-no verdict}" >&2
        exit 1
    fi
    echo "[*] host classification set. Put the earbuds in their case, take them out, wait for the"
    echo "    connection, then press Enter."
    read -r _

    echo "[*] live map before load:"
    report_live_maps "$lo" "$hi"

    local gw rel_acl="$REL_DIR/$name-acl.txt"
    gw=$(ip -4 route show default dev "$IFACE" 2>/dev/null | awk '{print $3; exit}')
    [ -n "$gw" ] || { echo "[FAIL] no default gateway for the ICMP load on $IFACE" >&2; exit 1; }

    python3 "$HERE/hci-acl-capture.py" "$LOAD_S" "$rel_acl" --hci "$HCI" > "$DIR/$name-capture.log" 2>&1 &
    local cap=$!
    echo "[*] ICMP load: $LOAD_S s, 1200-byte payload @ 8 ms, via $IFACE to $gw -- music playing!"
    timeout "$LOAD_S" ping -q -i 0.008 -s 1200 -I "$IFACE" "$gw" > "$DIR/$name-ping.txt" 2>&1 || true
    wait "$cap" || true

    local stats
    stats=$(bash "$HERE/analyze-stalls.sh" "$DIR/$name-acl.txt" "$HANDLE" 2>&1 || true)
    echo "[*] result ($name): $stats"
    echo "$stats" > "$DIR/$name-stats.txt"
    echo "[*] live map after load:"
    report_live_maps "$lo" "$hi"
}

echo "[*] positive control: 3 phases, order fixed (open -> restricted -> confined)"
run_phase open "$ALL_USABLE"
run_phase restricted "$RESTRICTED"
run_phase confined "$CONFINED"

echo
echo "=== summary ==="
for p in open restricted confined; do
    printf '%-10s %s\n' "$p" "$(cat "$DIR/$p-stats.txt" 2>/dev/null || echo 'missing')"
done
echo "Raw traces: $DIR"
