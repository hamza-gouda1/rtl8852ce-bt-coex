#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# link-soak.sh - hold the Wi-Fi link steady and compare A2DP coex policies by
# link loss, A2DP packet delivery, and stalls without toggling the radio.
#
# Usage (Wi-Fi associated, A2DP playing):
#   sudo bash scripts/link-soak.sh [-P] [-r] [-N] [-l MBPS] [-i IFACE] [SECONDS] POLICY...
#   -P        disable periodic ping (recommended for testing true BTC_WIDLE)
#   -r        enable firmware TDMA/CYCLE reports (btc_rpt_wl_all=Y, patch 0003)
#   -l MBPS   run a local UDP flood to the default gateway capped at MBPS Mbit/s
#   -i IFACE  wireless interface (default: auto-detected connected managed iface)
#   -N        skip PII sanitization (raw local debugging only)
#   default: 90 1282 -1 1282 -1
set -u

NO_PING=0
RPT=0
SCRUB=1
MBPS=0
IF=""
HCI=${HCI:-hci0}

while getopts "PrNl:i:h" o; do
    case $o in
        P) NO_PING=1 ;;
        r) RPT=1 ;;
        N) SCRUB=0 ;;
        l) MBPS=$OPTARG ;;
        i) IF=$OPTARG ;;
        h) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "usage: $0 [-P] [-r] [-N] [-l MBPS] [-i IFACE] [SECONDS] POLICY..." >&2; exit 2 ;;
    esac
done
shift $((OPTIND - 1))

case $MBPS in ''|*[!0-9]*) echo "[FAIL] -l takes a whole number of Mbit/s" >&2; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }

DUR=90
case ${1:-} in ''|*[!0-9]*) ;; *) DUR=$1; shift ;; esac
[ $# -gt 0 ] || set -- 1282 -1 1282 -1

REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1   # hci-acl-capture.py writes only below the cwd
P=/sys/module/rtw89_core/parameters/btc_policy_override
RPT_P=/sys/module/rtw89_core/parameters/btc_rpt_wl_all
[ -w "$P" ] || { echo "[FAIL] needs rtw89_core.btc_policy_override (patch 0002)" >&2; exit 1; }
[ "$RPT" -eq 0 ] || [ -w "$RPT_P" ] || { echo "[FAIL] -r needs rtw89_core.btc_rpt_wl_all (patch 0003)" >&2; exit 1; }

if [ -z "$IF" ]; then
    IF=$(iw dev 2>/dev/null | awk '$1 == "Interface" { iface=$2 } $1 == "type" && $2 == "managed" { print iface; exit }')
    [ -n "$IF" ] || IF=$(iw dev 2>/dev/null | awk '$1 == "Interface" { print $2; exit }')
fi
[ -n "$IF" ] || { echo "[FAIL] no wireless interface found" >&2; exit 1; }

BTC=/sys/kernel/debug/rtw89/btc_info
for p in /sys/kernel/debug/ieee80211/phy*/rtw89/btc_info; do
    [ -r "$p" ] && { BTC=$p; break; }
done
if [ "$BTC" = "/sys/kernel/debug/rtw89/btc_info" ]; then
    case $(journalctl -k -b --no-pager 2>/dev/null | grep -E 'rtw89: debugfs dir created|failed to create debugfs dir' | tail -1 || true) in
        *"dir created"*) ;;
        *) BTC=/nonexistent ;;
    esac
fi

STAMP=$(date +%Y%m%d-%H%M%S)
OUT="data/link-soak-$STAMP"
mkdir -p "$OUT" || exit 1

POL0=$(cat "$P" 2>/dev/null || echo -1)
RPT0=$(cat "$RPT_P" 2>/dev/null || echo N)
LOADPID=""

cleanup() {
    if [ -n "$LOADPID" ]; then kill "$LOADPID" 2>/dev/null || true; fi
    echo "${POL0:--1}" > "$P" 2>/dev/null || true
    if [ -w "$RPT_P" ]; then echo "${RPT0:-N}" > "$RPT_P" 2>/dev/null || true; fi
    if [ "$SCRUB" -eq 1 ] && [ -f "$REPO/scripts/sanitize-telemetry.py" ]; then
        python3 "$REPO/scripts/sanitize-telemetry.py" --in-place "$OUT" >/dev/null 2>&1 || true
    fi
    if [ -n "${SUDO_USER:-}" ]; then chown -R "$SUDO_USER": "$OUT" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

[ "$RPT" -eq 1 ] && echo Y > "$RPT_P"

{
    echo "# link-soak $STAMP dur=${DUR}s ping=$((1 - NO_PING)) udp=${MBPS}Mbit/s rtw89_core $(cat /sys/module/rtw89_core/version 2>/dev/null)"
    iw dev "$IF" link | grep -E "SSID|freq|signal" | sed 's/^/# /'
} | tee "$OUT/soak.txt"

n=0
for pol in "$@"; do
    n=$((n + 1))
    echo "$pol" > "$P"
    sleep 2
    GW=$(ip -4 route show default dev "$IF" 2>/dev/null | awk '{ print $3; exit }')
    [ "$MBPS" -gt 0 ] && [ -z "$GW" ] && { echo "[FAIL] -l requires an IPv4 default gateway on $IF" >&2; exit 1; }

    T0=$(date +%s)
    ACL="$OUT/$n-acl.txt"
    CAP_LOG="$OUT/$n-capture.log"
    LB0=$(cat "/sys/class/net/$IF/statistics/tx_bytes" 2>/dev/null || echo 0)
    if [ "$MBPS" -gt 0 ]; then
        python3 -I -c '
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, sys.argv[3].encode())
buf = bytes(1400)
t0 = time.monotonic(); end = t0 + float(sys.argv[2])
rate = int(sys.argv[4]) * 1e6 / 8
sent = 0
while time.monotonic() < end:
    ahead = sent / rate - (time.monotonic() - t0)
    if ahead > 0:
        time.sleep(ahead)
    try:
        s.sendto(buf, (sys.argv[1], 9)); sent += len(buf)
    except OSError:
        time.sleep(0.001)
' "$GW" $((DUR + 2)) "$IF" "$MBPS" > "$OUT/$n-load.log" 2>&1 &
        LOADPID=$!
    fi

    python3 scripts/hci-acl-capture.py "$DUR" "$ACL" --hci "$HCI" > "$CAP_LOG" 2>&1 &
    CAP=$!

    PING="disabled"
    if [ "$NO_PING" -eq 0 ]; then
        if [ -n "$GW" ]; then
            PING=$(ping -I "$IF" -i 0.5 -w "$DUR" -q "$GW" 2>&1 \
                | awk -F'[ ,/]+' '/packet loss/ { for (i=1;i<=NF;i++) if ($i ~ /%$/) l=$i } /^rtt/ { a=$8 } END { printf "%s loss, avg %s", (l ? l : "?"), (a ? a " ms" : "-") }')
        else
            PING="no-gw"
        fi
    fi
    wait "$CAP" || true
    if [ -n "$LOADPID" ]; then
        kill "$LOADPID" 2>/dev/null || true
        wait "$LOADPID" 2>/dev/null || true
        LOADPID=""
    fi
    LB1=$(cat "/sys/class/net/$IF/statistics/tx_bytes" 2>/dev/null || echo 0)
    LKBS="-"
    if [ "$MBPS" -gt 0 ]; then
        LKBS=$(awk -v a="$LB0" -v b="$LB1" -v d="$DUR" 'BEGIN { printf "%.0f kB/s", (b - a) / d / 1000 }')
    fi

    EV=$(journalctl -k --since "@$T0" --no-pager 2>/dev/null \
        | grep -E "$IF: (deauthenticated|disassociated|authentication with .* timed out|associated)" \
        | sed -E 's/^\S+ \S+ (\S+) \S+ kernel: /\1 /' || true)
    N=0
    [ -n "$EV" ] && N=$(printf "%s\n" "$EV" | grep -c . || true)

    PK=0
    [ -s "$ACL" ] && PK=$(($(wc -l < "$ACL") - 1))
    [ "$PK" -lt 0 ] && PK=0
    BPS=$(tail -n +2 "$ACL" 2>/dev/null | awk -v d="$DUR" '
        { c[$2]++; b[$2] += $3 }
        END { m = 0; for (h in c) if (c[h] > m) { m = c[h]; best = h }
              printf "%.1f", (m ? b[best] : 0) / d / 1000 }')
    STALL_LINE=$(bash scripts/analyze-stalls.sh "$ACL" 2>&1 || true)
    STALLS=$(echo "$STALL_LINE" | sed -n 's/.*stalls > 50 ms: \([0-9]*\).*/\1/p')
    VALID=valid
    [ "$PK" -lt $((DUR * 30)) ] && VALID="INVALID (A2DP not streaming)"

    TD="-"
    if [ -r "$BTC" ]; then
        cat "$BTC" > "$OUT/$n-btc.txt" 2>/dev/null || true
        TD=$(grep -m1 tdma_policy "$OUT/$n-btc.txt" 2>/dev/null \
            | sed -n 's/.*type:\([0-9]*\), rx_flow_ctrl:\([0-9]*\).*policy_type:\([0-9]*\).*/type\1\/rxfl\2\/pol\3/p')
    fi
    echo "override $pol | ${DUR}s | A2DP $PK pkts (${BPS} kB/s) | stalls>50ms ${STALLS:-?} | udp $LKBS | ping $PING | link events $N | fw tdma ${TD:--} | $VALID" | tee -a "$OUT/soak.txt"
    [ "$N" -gt 0 ] && printf "%s\n" "$EV" | sed 's/^/    /' | tee -a "$OUT/soak.txt"
done
echo "[*] results: $OUT"
