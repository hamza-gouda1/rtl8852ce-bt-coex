#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# btc-h2c-ack-probe.sh - record the Wi-Fi firmware's verdict on the coex
# policy H2C (SET_CX_POLICY, class 0x10 / func 3) and the live TDMA report.
#
# Needs the patch-0003 rtw89 build (debug messages compiled in, module
# parameters btc_tdma_fver, btc_tdma_fmt, btc_policy_no_slot and
# btc_rpt_wl_all).
#
# Usage (Wi-Fi associated, A2DP playing):
#   sudo bash scripts/btc-h2c-ack-probe.sh [-d SECONDS] [-N] [STEP...]
#   -d SECONDS  dwell time per step (default: 6)
#   -N          skip PII sanitization (raw local debugging only)
#   default steps: 0:-1:N 0:-1:Y 1:-1:Y 7:-1:Y 7:4:Y 3:4:Y 1:-1:N 7:4:N
set -u
DUR=6
SCRUB=1
while getopts "d:Nh" o; do
    case $o in
        d) DUR=$OPTARG ;;
        N) SCRUB=0 ;;
        h) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "usage: $0 [-d SECONDS] [-N] [STEP...]" >&2; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
case $DUR in ''|*[!0-9]*) echo "[FAIL] -d takes an integer number of seconds" >&2; exit 2 ;; esac

[ $# -gt 0 ] || set -- 0:-1:N 0:-1:Y 1:-1:Y 7:-1:Y 7:4:Y 3:4:Y 1:-1:N 7:4:N
P=/sys/module/rtw89_core/parameters
BTC=/sys/kernel/debug/rtw89/btc_info
[ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }
for f in debug_mask btc_tdma_fver btc_tdma_fmt btc_policy_no_slot btc_rpt_wl_all; do
    [ -w "$P/$f" ] || { echo "[FAIL] $P/$f missing: needs the patch-0003 build" >&2; exit 1; }
done
case $(journalctl -k -b --no-pager | grep -E 'rtw89: debugfs dir created|failed to create debugfs dir' | tail -1) in
    *"dir created"*) ;;
    *) echo "[FAIL] the loaded rtw89 did not create its debugfs dir; reboot first" >&2; exit 1 ;;
esac

REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT="$REPO/data/btc-h2c-ack-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
MASK0=$(cat "$P/debug_mask"); RPT0=$(cat "$P/btc_rpt_wl_all"); FV0=$(cat "$P/btc_tdma_fver")
FM0=$(cat "$P/btc_tdma_fmt"); NS0=$(cat "$P/btc_policy_no_slot")
restore() {
    echo "$MASK0" > "$P/debug_mask"; echo "$FV0" > "$P/btc_tdma_fver"; echo "$RPT0" > "$P/btc_rpt_wl_all"
    echo "$FM0" > "$P/btc_tdma_fmt"; echo "$NS0" > "$P/btc_policy_no_slot"
    if [ "$SCRUB" -eq 1 ] && [ -f "$REPO/scripts/sanitize-telemetry.py" ]; then
        python3 "$REPO/scripts/sanitize-telemetry.py" --in-place "$OUT" >/dev/null 2>&1 || true
    fi
    if [ -n "${SUDO_USER:-}" ]; then chown -R "$SUDO_USER": "$OUT" 2>/dev/null || true; fi
}
trap restore EXIT
trap 'exit 130' INT TERM

echo Y > "$P/btc_rpt_wl_all"
sleep 3
cat "$BTC" > "$OUT/btc_before.txt"
IFACE=$(iw dev 2>/dev/null | awk '$1 == "Interface" { iface=$2 } $1 == "type" && $2 == "managed" { print iface; exit }')
[ -n "$IFACE" ] || IFACE=$(iw dev 2>/dev/null | awk '$1 == "Interface" { print $2; exit }')
[ -n "$IFACE" ] && iw dev "$IFACE" link > "$OUT/wifi.txt" 2>&1
echo 0x3000 > "$P/debug_mask"
: > "$OUT/steps.txt"
for st in "$@"; do
    IFS=: read -r fm fv ns <<< "$st"
    T0=$(date +%s)
    echo "$ns" > "$P/btc_policy_no_slot"; echo "$fm" > "$P/btc_tdma_fmt"; echo "$fv" > "$P/btc_tdma_fver"
    sleep "$DUR"
    cat "$BTC" > "$OUT/btc_step-$fm-$fv-$ns.txt"
    journalctl -k --since "@$T0" --no-pager > "$OUT/kernel_step-$fm-$fv-$ns.txt" 2>&1
    ACKS=$(grep -o 'class: 16, func: 3, ret: [0-9]*' "$OUT/kernel_step-$fm-$fv-$ns.txt" | sed 's/.*ret: //' | sort | uniq -c | awk '{printf "ret%s x%s ", $2, $1}')
    LENS=$(grep -o 'policy type/len: [0-9a-fx]*/[0-9]*' "$OUT/kernel_step-$fm-$fv-$ns.txt" | sed 's/.*\///' | sort -u | tr '\n' ' ')
    TDMA=$(grep -h tdma_policy "$OUT/btc_step-$fm-$fv-$ns.txt" | sed 's/ *\[tdma_policy\] *: //; s/, wl_toggle.*policy_type/ policy/')
    printf "fmt=%s fver=%s noslot=%s | SET_CX_POLICY acks: %s| lens: %s| fw TDMA: %s\n" \
        "$fm" "$fv" "$ns" "${ACKS:-none }" "${LENS:-none }" "$TDMA" | tee -a "$OUT/steps.txt"
done
echo "$MASK0" > "$P/debug_mask"
echo "[*] results: $OUT"
