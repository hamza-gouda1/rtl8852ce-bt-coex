#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# btc-slot-ab.sh - compare slot-TLV encodings by their effect, on a link that
# stays up: for each STEP (FMT:FVER:ORDER7, see btc-slot-probe.sh) set the
# encoding (which re-sends every slot), then load Wi-Fi with a UDP stream to
# the gateway's discard port and record A2DP delivery (busiest ACL handle,
# kB/s), the load carried, gateway ping, link events and the firmware's
# accept/refuse codes. No radio toggling. Needs the patch-0007 build and
# 2.4 GHz (on 5 GHz the coex engine runs no TDMA, so slots are unused).
#
# Usage (Wi-Fi associated on 2.4 GHz, A2DP playing):
#   sudo bash scripts/btc-slot-ab.sh [-d SECONDS] [-L MBPS] STEP...
set -u
DUR=30
MBPS=10
while getopts "d:L:" o; do case $o in d) DUR=$OPTARG ;; L) MBPS=$OPTARG ;; *) exit 2 ;; esac; done
shift $((OPTIND - 1))
[ $# -gt 0 ] || set -- 7:2:N 7:2:Y 7:2:N 7:2:Y
[ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1
P=/sys/module/rtw89_core/parameters
for k in btc_slot_fmt btc_slot_fver btc_slot_order7 debug_mask; do
    [ -w "$P/$k" ] || { echo "[FAIL] needs the patch-0007 build ($k missing)" >&2; exit 1; }
done
IF=$(iw dev | awk '$1 == "Interface" { print $2; exit }')
FREQ=$(iw dev "$IF" link | awk '/freq:/ { print int($2) }')
[ "${FREQ:-0}" -lt 3000 ] || { echo "[FAIL] $IF is on ${FREQ} MHz; slots are only used on 2.4 GHz" >&2; exit 1; }
GW=$(ip -4 route show default dev "$IF" | awk '{ print $3; exit }')
OUT="data/btc-slot-ab-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT" || exit 1
MASK0=$(cat "$P/debug_mask")
LOADPID=""
restore() {
    [ -n "$LOADPID" ] && kill "$LOADPID" 2>/dev/null
    echo 0 > "$P/btc_slot_fmt"; echo -1 > "$P/btc_slot_fver"; echo N > "$P/btc_slot_order7"
    echo "$MASK0" > "$P/debug_mask"
    [ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER": "$OUT"
}
trap restore EXIT
{
    echo "# btc-slot-ab $(date '+%F %T') dur=${DUR}s load=${MBPS}Mbit/s rtw89_core $(cat /sys/module/rtw89_core/version)"
    iw dev "$IF" link | grep -E "SSID|freq|signal|bitrate" | sed 's/^/# /'
    echo "# step | fw acks for the re-send | A2DP kB/s | ACL packets | load kB/s | ping | link events"
} | tee "$OUT/summary.txt"
echo 0x1000 > "$P/debug_mask"
n=0
for st in "$@"; do
    n=$((n + 1))
    IFS=: read -r fm fv o7 <<< "$st"
    T0=$(date +%s)
    echo "$fm" > "$P/btc_slot_fmt"; echo "$fv" > "$P/btc_slot_fver"; echo "$o7" > "$P/btc_slot_order7"
    sleep 5
    ACKS=$(journalctl -k --since "@$T0" --no-pager | grep -o 'class: 16, func: 3, ret: [0-9]*' | sed 's/.*ret: //' | sort | uniq -c | awk '{ printf "ret%s x%s ", $2, $1 }')
    python3 -I -c '
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, sys.argv[3].encode())
buf = bytes(1400); rate = int(sys.argv[4]) * 1e6 / 8
t0 = time.monotonic(); end = t0 + float(sys.argv[2]); sent = 0
while time.monotonic() < end:
    ahead = sent / rate - (time.monotonic() - t0)
    if ahead > 0:
        time.sleep(ahead)
    try:
        s.sendto(buf, (sys.argv[1], 9)); sent += len(buf)
    except OSError:
        time.sleep(0.001)
' "$GW" $((DUR + 3)) "$IF" "$MBPS" > /dev/null 2>&1 &
    LOADPID=$!
    sleep 2
    TX0=$(cat "/sys/class/net/$IF/statistics/tx_bytes")
    TC=$(date +%s)
    ACL="$OUT/$(printf %02d "$n")-$fm-$fv-$o7-acl.txt"
    ping -I "$IF" -i 0.5 -w "$DUR" -q "$GW" > "$OUT/$(printf %02d "$n")-ping.txt" 2>&1 &
    PP=$!
    python3 scripts/hci-acl-capture.py "$DUR" "$ACL" --hci hci0 > /dev/null 2>&1
    TX1=$(cat "/sys/class/net/$IF/statistics/tx_bytes")
    wait "$PP"; kill "$LOADPID" 2>/dev/null; wait "$LOADPID" 2>/dev/null; LOADPID=""
    BPS=$(tail -n +2 "$ACL" | awk -v d="$DUR" '{ c[$2]++; b[$2] += $3 } END { m = 0; for (h in c) if (c[h] > m) { m = c[h]; best = h }; printf "%.1f", (m ? b[best] : 0) / d / 1000 }')
    PK=$(($(wc -l < "$ACL") - 1))
    LKB=$(( (TX1 - TX0) / DUR / 1000 ))
    PING=$(awk -F'[ ,/]+' '/packet loss/ { for (i=1;i<=NF;i++) if ($i ~ /%$/) l=$i } /^rtt/ { a=$8 } END { printf "%s/%sms", l, a }' "$OUT/$(printf %02d "$n")-ping.txt")
    EV=$(journalctl -k --since "@$TC" --no-pager | grep -cE "$IF: (deauthenticated|disassociated|authentication with .* timed out|associated)")
    printf "%02d %s | %s| %s | %s | %s | %s | %s\n" "$n" "$st" "${ACKS:-none }" "$BPS" "$PK" "$LKB" "$PING" "$EV" | tee -a "$OUT/summary.txt"
done
echo "[*] results: $OUT"
