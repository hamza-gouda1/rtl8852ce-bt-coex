#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# link-soak.sh - hold the Wi-Fi link steady and compare A2DP coex policies by
# link loss. For each POLICY (rtw89_core.btc_policy_override value, patch
# 0002; -1 = the driver's own choice) it waits SECONDS while pinging the
# gateway and recording ACL TX, then counts link events (deauthentication,
# disassociation, auth timeout, reassociation) in the kernel journal.
# Nothing toggles the radio, so this is the steady-state case: with patch
# 0005 a campus AP deauthenticated the station 8-9 s after associating
# under AUTO_TD20B1 (1282).
#
# A block counts only if A2DP was streaming (>= 100 ACL packets/s); the
# firmware TDMA readback is taken from btc_info when this load created it.
#
# Usage (Wi-Fi associated, A2DP playing):
#   sudo bash scripts/link-soak.sh [SECONDS] POLICY...
#   default: 90 1282 -1 1282 -1
set -u
[ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }
DUR=90
case ${1:-} in ''|*[!0-9]*) ;; *) DUR=$1; shift ;; esac
[ $# -gt 0 ] || set -- 1282 -1 1282 -1
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1   # hci-acl-capture.py writes only below the cwd
P=/sys/module/rtw89_core/parameters/btc_policy_override
[ -w "$P" ] || { echo "[FAIL] needs rtw89_core.btc_policy_override (patch 0002)" >&2; exit 1; }
IF=$(iw dev | awk '$1 == "Interface" { print $2; exit }')
BTC=/sys/kernel/debug/rtw89/btc_info
case $(journalctl -k -b --no-pager | grep -E 'rtw89: debugfs dir created|failed to create debugfs dir' | tail -1) in
    *"dir created"*) ;; *) BTC=/nonexistent ;;
esac
STAMP=$(date +%Y%m%d-%H%M%S)
OUT="data/link-soak-$STAMP"
mkdir -p "$OUT" || exit 1
trap 'echo -1 > "$P"; [ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER": "$OUT"' EXIT
{
    echo "# link-soak $STAMP dur=${DUR}s rtw89_core $(cat /sys/module/rtw89_core/version 2>/dev/null)"
    iw dev "$IF" link | grep -E "SSID|freq|signal" | sed 's/^/# /'
} | tee "$OUT/soak.txt"
n=0
for pol in "$@"; do
    n=$((n + 1))
    echo "$pol" > "$P"
    GW=$(ip -4 route show default dev "$IF" | awk '{ print $3; exit }')
    T0=$(date +%s)
    ACL="$OUT/$n-acl.txt"
    python3 scripts/hci-acl-capture.py "$DUR" "$ACL" --hci hci0 > /dev/null 2>&1 &
    CAP=$!
    PING=$(ping -I "$IF" -i 0.5 -w "$DUR" -q "$GW" 2>&1 | awk -F'[ ,/]+' '/packet loss/ { for (i=1;i<=NF;i++) if ($i ~ /%$/) l=$i } /^rtt/ { a=$8 } END { printf "%s loss, avg %s ms", l, a }')
    wait "$CAP"
    EV=$(journalctl -k --since "@$T0" --no-pager | grep -E "$IF: (deauthenticated|disassociated|authentication with .* timed out|associated)" | sed -E 's/^\S+ \S+ (\S+) \S+ kernel: /\1 /')
    N=$(printf "%s" "$EV" | grep -c .)
    PK=0; [ -s "$ACL" ] && PK=$(($(wc -l < "$ACL") - 1))
    VALID=valid; [ "$PK" -lt $((DUR * 100)) ] && VALID="INVALID (A2DP not streaming)"
    TD=$(grep -m1 tdma_policy "$BTC" 2>/dev/null | sed -n 's/.*type:\([0-9]*\), rx_flow_ctrl:\([0-9]*\).*policy_type:\([0-9]*\).*/type\1\/rxfl\2\/pol\3/p')
    echo "override $pol | ${DUR}s | A2DP packets $PK | ping $PING | link events $N | fw tdma ${TD:--} | $VALID" | tee -a "$OUT/soak.txt"
    [ "$N" -gt 0 ] && printf "%s\n" "$EV" | sed 's/^/    /' | tee -a "$OUT/soak.txt"
done
echo "[*] results: $OUT"
