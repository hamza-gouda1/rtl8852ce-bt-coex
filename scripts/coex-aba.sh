#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# coex-aba.sh - A/B/A harness for the Wi-Fi association cliff.
#
# Steps the laptop through a list of radio conditions while A2DP plays and
# scores each window with the same metric as docs/MEASUREMENTS.md
# (scripts/hci-acl-capture.py, stall = ACL TX gap > 50 ms). Every condition
# is reversible at runtime; nothing reloads a module or touches hci0's
# up/down state, and the guard keeps running as the AFH control.
#
# Conditions (applied idempotently, in the order given):
#   off            Wi-Fi radio off (nmcli radio wifi off)
#   assoc          Wi-Fi associated, 802.11 power save off, BT ignore-WLAN-act 0
#   assoc-ps       Wi-Fi associated, 802.11 power save on
#   assoc-ignwl    Wi-Fi associated, power save off, BT ignore-WLAN-act 1
#   assoc-ps-ignwl both
#   assoc-fver4    Wi-Fi associated, TDMA policy TLV sent with fver 4 instead
#                  of the driver's 3 (needs the patch-0003 build: module
#                  parameter rtw89_core.btc_tdma_fver); other assoc* windows
#                  reset it to -1 (driver default) when the parameter exists
#   assoc-v3       Wi-Fi associated, TDMA policy TLV in the stock encoding
#                  (v3 body, version 3: btc_tdma_fmt=3 btc_tdma_fver=3), which
#                  the 8852C firmware refuses - the control condition on a
#                  build that carries the patch-0005 fix
#   assoc-tdma7    Wi-Fi associated, TDMA policy TLV in the encoding the
#                  8852C firmware accepts (3-byte TLV header, version 4:
#                  btc_tdma_fmt=7 btc_tdma_fver=4, patch-0003 build). The
#                  firmware keeps the last ACCEPTED TDMA until its next
#                  download, so put an "off" window (radio off -> firmware
#                  re-download on start) between conditions; an off window
#                  sets the encoding of the window after it before Wi-Fi
#                  comes back, so the reconnect cannot leave an accepted
#                  policy running into a control window.
#   assoc-pauto    Wi-Fi associated, A2DP coex policy forced to PAUTO_TD20B1
#                  (1538: 20 ms Wi-Fi / up to 250 ms BT, with the null-frame
#                  power-save handshake so the AP buffers during BT slots)
#                  instead of the driver's choice; needs patch 0002's
#                  rtw89_core.btc_policy_override. The driver picks the
#                  handshake-less AUTO_TD20B1 (1282) whenever it rates Wi-Fi
#                  idle, and with patch 0005 that policy runs: a campus AP
#                  then deauthenticated the laptop every 8-9 s.
#   assoc-pauto50  same, PAUTO_TD50B1 (1536: 50 ms Wi-Fi slot)
#   assoc-td20     A2DP policy forced to AUTO_TD20B1 (1282), the idle policy
#                  before patch 0006: recreates patch 0005's behaviour on a
#                  0006 build, as the control for 0006's fix
#                  Other windows reset the override to -1 (driver's choice);
#                  an off window sets the next window's value, as for the
#                  encoding.
# Plain "assoc" uses the loaded build's default encoding: refused on the
# patch-0003 build, accepted (the fix) on the patch-0005 build.
#
# With the patch-0003 build, debug_mask is set to FW (0x1000) for the run
# and every window records the firmware's done-ack codes for SET_CX_POLICY
# (0 = accepted, 3 = refused) and the live firmware TDMA state (with -r).
#
# "BT ignore-WLAN-act" is Realtek's vendor mailbox command 0xfc8f with
# sub-command 0x1B (HCI_VENDOR_SUB_CMD_BT_ENABLE_IGNORE_WLAN_ACT_CMD in
# Realtek's rtk_coex.h): payload [0x1B, 0x01, value]. It is sent through
# scripts/hci-cmd.py, so the controller's Command Complete status is checked.
#
# Per window the harness records: btc_info before/after (if debugfs is
# readable), iw link + power_save, a light ping to the gateway (Wi-Fi health
# while associated), the guard journal for the window, and the ACL capture.
#
# Usage (music must already be playing to the earbuds):
#   sudo bash scripts/coex-aba.sh [-r] [-P] [-N] [-l MODE] [-L MBPS] [-d SECONDS] [-s SETTLE] [-i IFACE] COND...
#   -P  disable periodic ping (for testing true BTC_WIDLE without ping traffic)
#   -N  skip PII sanitization (raw local debugging only)
#   -r  request the firmware's TDMA + CYCLE reports for the whole run
#       (patch-0003 parameter rtw89_core.btc_rpt_wl_all), so each btc_info
#       snapshot shows the TDMA state the firmware is actually running
#   -l  load Wi-Fi during every associated window (a stand-in for a busy AP;
#       off windows stay unloaded). The load starts 2 s before the capture
#       and its throughput over the capture is recorded per window.
#       down  4 parallel HTTP downloads to /dev/null (Wi-Fi receive). URL from
#             $COEX_LOAD_URL, default Cloudflare's speed-test endpoint. On a
#             phone hotspot this uses mobile data, roughly link rate x DUR
#             per associated window (e.g. 50 Mbit/s x 15 s = ~95 MB).
#       udp   a UDP flood to the gateway's discard port (Wi-Fi transmit).
#             Local only: it never leaves the AP, so no mobile data.
#   -L  cap the udp load at MBPS Mbit/s (default: unlimited). An unlimited
#       flood got the laptop deauthenticated by a campus AP; a cap keeps the
#       link up while still loading it.
# The summary's last column counts link events per window (deauth,
# disassociation, auth timeouts, reassociation): a window with any is not a
# clean "associated" condition.
#   default sequence: off assoc assoc-ps assoc assoc-ignwl assoc off
# On exit (normal, error or Ctrl-C) it restores: ignore-WLAN-act 0, the
# original power-save setting, and the Wi-Fi radio on.
set -u

DUR=15
SETTLE=5
IFACE=""
HCI=${HCI:-hci0}
RPT=0
NO_PING=0
SCRUB=1
LOAD=none
MBPS=0
while getopts "rPNl:L:d:s:i:" o; do
    case $o in
        r) RPT=1 ;;
        P) NO_PING=1 ;;
        N) SCRUB=0 ;;
        l) LOAD=$OPTARG ;;
        L) MBPS=$OPTARG ;;
        d) DUR=$OPTARG ;;
        s) SETTLE=$OPTARG ;;
        i) IFACE=$OPTARG ;;
        *) echo "usage: $0 [-r] [-P] [-N] [-l down|udp] [-L MBPS] [-d SECONDS] [-s SETTLE] [-i IFACE] COND..." >&2; exit 2 ;;
    esac
done
case $LOAD in none|down|udp) ;; *) echo "[FAIL] -l takes down or udp" >&2; exit 2 ;; esac
case $MBPS in ''|*[!0-9]*) echo "[FAIL] -L takes a whole number of Mbit/s" >&2; exit 2 ;; esac
LOAD_URL=${COEX_LOAD_URL:-https://speed.cloudflare.com/__down?bytes=2000000000}
shift $((OPTIND - 1))
[ $# -gt 0 ] || set -- off assoc assoc-ps assoc assoc-ignwl assoc off

[ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo (monitor channel, iw, raw HCI)" >&2; exit 1; }
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1
HCICMD=(python3 "$REPO/scripts/hci-cmd.py" --hci "$HCI")
BTC=/sys/kernel/debug/rtw89/btc_info
PARAMS=/sys/module/rtw89_core/parameters
# Never read a debugfs tree left behind by an unloaded module (patch 0001
# without 0004): its files point at freed code and every read oopses.
LASTDBG=$(journalctl -k -b --no-pager | grep -E 'rtw89: debugfs dir created|failed to create debugfs dir' | tail -1)
case $LASTDBG in
    *"dir created"*) ;;
    *) echo "[WARN] the loaded rtw89 did not create its debugfs dir; btc_info snapshots disabled (reboot to fix)" >&2
       BTC=/nonexistent ;;
esac

for c in "$@"; do
    case $c in off|assoc|assoc-ps|assoc-ignwl|assoc-ps-ignwl|assoc-fver4|assoc-tdma7|assoc-v3|assoc-pauto|assoc-pauto50|assoc-td20) ;;
        *) echo "[FAIL] unknown condition '$c'" >&2; exit 2 ;; esac
done

NEED0003=$RPT
for c in "$@"; do case $c in assoc-fver4|assoc-tdma7|assoc-v3) NEED0003=1 ;; esac; done
for c in "$@"; do case $c in assoc-pauto*|assoc-td20)
    [ -w "$PARAMS/btc_policy_override" ] || { echo "[FAIL] $c needs rtw89_core.btc_policy_override (patch 0002)" >&2; exit 1; } ;;
esac; done
if [ "$NEED0003" = 1 ] && { [ ! -w "$PARAMS/btc_tdma_fver" ] || [ ! -w "$PARAMS/btc_tdma_fmt" ] || [ ! -w "$PARAMS/btc_rpt_wl_all" ]; }; then
    echo "[FAIL] -r / assoc-fver4 / assoc-tdma7 need the patch-0003 rtw89 build (btc_tdma_fver, btc_tdma_fmt, btc_rpt_wl_all)" >&2; exit 1
fi

if [ -z "$IFACE" ]; then
    IFACE=$(iw dev 2>/dev/null | awk '$1 == "Interface" { iface=$2 } $1 == "type" && $2 == "managed" { print iface; exit }')
    [ -n "$IFACE" ] || IFACE=$(iw dev | awk '$1 == "Interface" { print $2; exit }')
fi
[ -n "$IFACE" ] || { echo "[FAIL] no Wi-Fi interface found" >&2; exit 1; }
SSID0=$(iw dev "$IFACE" link | awk -F': ' '/SSID/ { print $2 }')
PS0=$(iw dev "$IFACE" get power_save | awk '{ print $3 }')
[ -n "$SSID0" ] || { echo "[FAIL] $IFACE is not associated; associate to the test AP first" >&2; exit 1; }

GW=$(ip -4 route show default dev "$IFACE" 2>/dev/null | awk '{ print $3; exit }')
[ "$LOAD" = udp ] && [ -z "$GW" ] && { echo "[FAIL] -l udp needs an IPv4 default gateway on $IFACE" >&2; exit 1; }

# Run the download as the invoking user, not root.
as_user() { if [ -n "${SUDO_USER:-}" ]; then sudo -u "$SUDO_USER" "$@"; else "$@"; fi; }

if [ "$LOAD" = down ]; then
    GOT=$(as_user curl -s -o /dev/null -w '%{size_download}' --max-time 3 "$LOAD_URL")
    [ "${GOT%.*}" -gt 100000 ] 2>/dev/null || { echo "[FAIL] -l down: $LOAD_URL gave ${GOT:-0} bytes in 3 s; set COEX_LOAD_URL to a large file" >&2; exit 1; }
    NA=0; for c in "$@"; do case $c in assoc*) NA=$((NA + 1)) ;; esac; done
    echo "[*] -l down: probe fetched $((GOT / 1000)) kB in 3 s; $NA loaded windows will download about $((GOT * (DUR + 2) * NA / 3 / 1000000)) MB (mobile data on a hotspot)"
fi

load_start() {   # $1 log file; starts the load in the background, prints the PIDs
    # The background jobs must not hold the caller's stdout: LOADPIDS=$(...)
    # waits for every holder of that pipe, which would run the whole load
    # before the capture instead of during it.
    case $LOAD in
        down)
            for _ in 1 2 3 4; do
                as_user curl -sS -o /dev/null --max-time $((DUR + 4)) "$LOAD_URL" >> "$1" 2>&1 &
                echo $!
            done ;;
        udp)
            python3 -I -c '
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, sys.argv[3].encode())
buf = bytes(1400)
t0 = time.monotonic(); end = t0 + float(sys.argv[2])
rate = int(sys.argv[4]) * 1e6 / 8          # bytes/s, 0 = unlimited
sent = 0
while time.monotonic() < end:
    if rate:
        ahead = sent / rate - (time.monotonic() - t0)
        if ahead > 0:
            time.sleep(ahead)
    try:
        s.sendto(buf, (sys.argv[1], 9)); sent += len(buf)
    except OSError:
        time.sleep(0.001)
' "$GW" $((DUR + 4)) "$IFACE" "$MBPS" >> "$1" 2>&1 &
            echo $! ;;
    esac
}

ifbytes() {   # rx or tx byte counter of the Wi-Fi interface
    cat "/sys/class/net/$IFACE/statistics/$1_bytes" 2>/dev/null || echo 0
}

STAMP=$(date +%Y%m%d-%H%M%S)
OUT="data/coex-aba-$STAMP"
mkdir -p "$OUT" || exit 1
SUMMARY="$OUT/summary.txt"

ignwl() {   # $1 = 0|1; prints the verified status
    local r
    r=$("${HCICMD[@]}" 0x3f 0x008f 0x1b 0x01 "0x0$1" 2>&1)
    echo "$r" | head -1
}

fver() {   # $1 = TLV fmt (0|1|3|7), $2 = fver (-1|N); no-op without the patch-0003 build
    [ -w "$PARAMS/btc_tdma_fmt" ] && echo "$1" > "$PARAMS/btc_tdma_fmt"
    [ -w "$PARAMS/btc_tdma_fver" ] && echo "$2" > "$PARAMS/btc_tdma_fver"
    [ -r "$PARAMS/btc_tdma_fver" ] && echo "fmt $(cat "$PARAMS/btc_tdma_fmt" 2>/dev/null || echo -) fver $(cat "$PARAMS/btc_tdma_fver")"
}

enc_for() {   # $1 condition -> "FMT FVER" for the TDMA TLV
    case $1 in
        *tdma7) echo "7 4" ;;
        *fver4) echo "0 4" ;;
        *v3)    echo "3 3" ;;
        *)      echo "0 -1" ;;
    esac
}

pol_for() {   # $1 condition -> btc_policy_override value
    case $1 in
        *pauto50) echo 1536 ;;
        *pauto)   echo 1538 ;;
        *td20)    echo 1282 ;;
        *)        echo -1 ;;
    esac
}

policy() {   # $1 override value; no-op without patch 0002
    [ -w "$PARAMS/btc_policy_override" ] && echo "$1" > "$PARAMS/btc_policy_override"
    [ -r "$PARAMS/btc_policy_override" ] && echo "policy $(cat "$PARAMS/btc_policy_override")"
}

MASK0=""
if [ -w "$PARAMS/debug_mask" ] && [ -w "$PARAMS/btc_tdma_fmt" ]; then
    MASK0=$(cat "$PARAMS/debug_mask")
fi

restore() {
    echo "[*] restoring: ignore-WLAN-act 0, power_save $PS0, Wi-Fi radio on, TDMA fver default, reports off"
    # shellcheck disable=SC2086
    [ -n "${LOADPIDS:-}" ] && kill $LOADPIDS 2>/dev/null
    ignwl 0 >/dev/null 2>&1
    fver 0 -1 >/dev/null 2>&1
    policy -1 >/dev/null 2>&1
    [ -n "$MASK0" ] && echo "$MASK0" > "$PARAMS/debug_mask"
    [ -w "$PARAMS/btc_rpt_wl_all" ] && echo N > "$PARAMS/btc_rpt_wl_all"
    nmcli radio wifi on >/dev/null 2>&1
    wait_assoc 40 >/dev/null 2>&1 && iw dev "$IFACE" set power_save "$PS0" 2>/dev/null
    if [ "$SCRUB" -eq 1 ] && [ -f "$REPO/scripts/sanitize-telemetry.py" ]; then
        python3 "$REPO/scripts/sanitize-telemetry.py" --in-place "$OUT" >/dev/null 2>&1 || true
    fi
    [ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER": "$OUT" 2>/dev/null
}

wait_assoc() {   # $1 timeout s; success when the link is up on any SSID
    local t=0
    while [ "$t" -lt "$1" ]; do
        iw dev "$IFACE" link 2>/dev/null | grep -q '^Connected' && return 0
        sleep 1; t=$((t + 1))
    done
    return 1
}

set_ps() { iw dev "$IFACE" set power_save "$1"; }

apply() {   # $1 condition, $2 next condition; echoes a one-line state description
    case $1 in
        off)
            ignwl 0 >/dev/null
            # Set the NEXT window's TDMA encoding before Wi-Fi comes back: the
            # reconnect sends a policy, and an accepted one keeps running.
            # shellcheck disable=SC2046
            fver $(enc_for "${2:-}") >/dev/null
            policy "$(pol_for "${2:-}")" >/dev/null
            nmcli radio wifi off
            ;;
        assoc*)
            if ! iw dev "$IFACE" link 2>/dev/null | grep -q '^Connected'; then
                nmcli radio wifi on
                wait_assoc 40 || { echo "[FAIL] no re-association within 40 s" >&2; return 1; }
            fi
            case $1 in *-ps*) set_ps on ;; *) set_ps off ;; esac
            # shellcheck disable=SC2046
            F="$(fver $(enc_for "$1")) $(policy "$(pol_for "$1")")"
            case $1 in *ignwl) echo "ignwl 1: $(ignwl 1) $F" ;; *) echo "ignwl 0: $(ignwl 0) $F" ;; esac
            ;;
    esac
}

trap restore EXIT
trap 'exit 130' INT TERM
[ "$RPT" = 1 ] && echo Y > "$PARAMS/btc_rpt_wl_all"
[ -n "$MASK0" ] && echo 0x1000 > "$PARAMS/debug_mask"

# Probe: is the vendor mailbox opcode accepted at all? (0 = default state.)
PROBE=$(ignwl 0)
echo "[*] vendor mailbox probe 0xfc8f [1b 01 00]: $PROBE"
{
    echo "# coex-aba $STAMP  iface=$IFACE ssid=$SSID0 ps0=$PS0 dur=${DUR}s settle=${SETTLE}s"
    echo "# kernel $(uname -r); rtw89_core $(cat /sys/module/rtw89_core/version 2>/dev/null); reports(-r)=$RPT; load(-l)=$LOAD cap(-L)=${MBPS}Mbit/s; vendor probe: $PROBE"
    [ "$LOAD" = down ] && echo "# load URL: $LOAD_URL"
    iw dev "$IFACE" info | sed 's/^/# /'
    echo "# window | condition | packets | rate/s | kB/s | stalls>50ms | starvation s | p95 | worst | ping loss/avg | ps | state | guard | SET_CX_POLICY acks | fw TDMA before -> after | Wi-Fi load kB/s | link events"
} > "$SUMMARY"

n=0
CONDS=("$@")
for c in "$@"; do
    NEXT=${CONDS[$((n + 1))]:-}
    n=$((n + 1))
    W=$(printf "%02d-%s" "$n" "$c")
    WD="$OUT/$W"
    mkdir -p "$WD"
    echo "[*] window $W: applying"
    T0=$(date +%s)
    STATE=$(apply "$c" "$NEXT") || { echo "[FAIL] could not apply $c" | tee -a "$SUMMARY"; break; }
    sleep "$SETTLE"
    [ -r "$BTC" ] && cat "$BTC" > "$WD/btc_before.txt" 2>/dev/null
    { iw dev "$IFACE" link; iw dev "$IFACE" get power_save; } > "$WD/wifi.txt" 2>&1
    PS=$(iw dev "$IFACE" get power_save 2>/dev/null | awk '{ print $3 }')
    PINGPID=""
    if [ "$NO_PING" -eq 0 ] && [ "$c" != off ] && [ -n "$GW" ]; then
        ping -I "$IFACE" -i 0.2 -w "$DUR" -q "$GW" > "$WD/ping.txt" 2>&1 &
        PINGPID=$!
    fi
    # The stock rtw89 reverts BT ignore-WLAN-act whenever a BT info report
    # shows it set while Wi-Fi is on (coex.c, _update_bt_info: igno_wl ->
    # _set_bt_ignore_wlan_act(false)), so re-assert it every 0.25 s during
    # an ignwl window and log every verified status.
    LOADPIDS=""
    LDIR=""
    if [ "$c" != off ] && [ "$LOAD" != none ]; then
        LOADPIDS=$(load_start "$WD/load.log")
        case $LOAD in down) LDIR=rx ;; udp) LDIR=tx ;; esac
        sleep 2
    fi
    LB0=$( [ -n "$LDIR" ] && ifbytes "$LDIR" )
    REPID=""
    case $c in *ignwl)
        ( while :; do echo "$(date +%s.%N) $(ignwl 1)"; sleep 0.25; done ) > "$WD/ignwl-sends.txt" 2>&1 &
        REPID=$! ;;
    esac
    TC=$(date +%s)
    python3 scripts/hci-acl-capture.py "$DUR" "$WD/acl.txt" --hci "$HCI" > "$WD/capture.log" 2>&1
    LKBS="-"
    if [ -n "$LDIR" ]; then
        LKBS="$LOAD $LDIR $(awk -v a="$LB0" -v b="$(ifbytes "$LDIR")" -v d="$DUR" 'BEGIN { printf "%.0f", (b - a) / d / 1000 }')"
        # shellcheck disable=SC2086
        kill $LOADPIDS 2>/dev/null
        # shellcheck disable=SC2086
        wait $LOADPIDS 2>/dev/null
    fi
    [ -n "$REPID" ] && { kill "$REPID" 2>/dev/null; wait "$REPID" 2>/dev/null; }
    [ -n "$PINGPID" ] && wait "$PINGPID"
    [ -r "$BTC" ] && cat "$BTC" > "$WD/btc_after.txt" 2>/dev/null
    journalctl -t bt-afh-guard --since "@$T0" --no-pager > "$WD/guard.txt" 2>&1
    LINE=$(bash scripts/analyze-stalls.sh "$WD/acl.txt" 2>&1)
    PKTS=$(echo "$LINE" | sed -n 's/.*TX ACL packets \([0-9]*\).*/\1/p')
    RATE=$(awk -v p="${PKTS:-0}" -v d="$DUR" 'BEGIN { printf "%.1f", p / d }')
    # Delivered audio bytes/s on the busiest handle: packets/s alone misleads
    # when the encoder changes its packet size while the sink falls behind.
    BPS=$(tail -n +2 "$WD/acl.txt" 2>/dev/null | awk -v d="$DUR" '
        { c[$2]++; b[$2] += $3 }
        END { m = 0; for (h in c) if (c[h] > m) { m = c[h]; best = h }
              printf "%.1f", (m ? b[best] : 0) / d / 1000 }')
    STALLS=$(echo "$LINE" | sed -n 's/.*stalls > 50 ms: \([0-9]*\).*/\1/p')
    STARV=$(echo "$LINE" | sed -n 's/.*starvation: \([0-9.]*\) s.*/\1/p')
    P95=$(echo "$LINE" | sed -n 's/.*p95 \([^|]*\) |.*/\1/p')
    WORST=$(echo "$LINE" | sed -n 's/.*worst \(.*\)$/\1/p')
    PING="-"
    [ -s "$WD/ping.txt" ] && PING=$(awk -F'[ ,/]+' '/packet loss/ { for (i=1;i<=NF;i++) if ($i ~ /%$/) l=$i } /^rtt/ { a=$8 } END { printf "%s/%s", (l ? l : "?"), (a ? a "ms" : "-") }' "$WD/ping.txt")
    GUARD=$(grep -c 'live map' "$WD/guard.txt" 2>/dev/null)
    OVL=$(grep -o '[0-9]* overlap' "$WD/guard.txt" 2>/dev/null | sort -u | tr '\n' ' ')
    ACKS="-"
    if [ -n "$MASK0" ]; then
        journalctl -k --since "@$T0" --no-pager > "$WD/kernel.txt" 2>&1
        ACKS=$(grep -o 'class: 16, func: 3, ret: [0-9]*' "$WD/kernel.txt" | sed 's/.*ret: //' | sort | uniq -c | awk '{ printf "ret%s x%s ", $2, $1 }')
        ACKS=${ACKS:-none}
    fi
    # Link events during the capture (the reconnect before it is expected).
    LINKEV=$(journalctl -k --since "@$TC" --no-pager 2>/dev/null | grep -cE "$IFACE: (deauthenticated|disassociated|authentication with .* timed out|associated)")
    tdma_of() { grep -m1 -h tdma_policy "$1" 2>/dev/null | sed -n 's/.*type:\([0-9]*\), rx_flow_ctrl:\([0-9]*\).*policy_type:\([0-9]*\).*/type\1\/rxfl\2\/pol\3/p'; }
    TD="$(tdma_of "$WD/btc_before.txt") -> $(tdma_of "$WD/btc_after.txt")"
    printf "%s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | guard readbacks %s: %s | %s | %s | %s | %s\n" \
        "$W" "$c" "${PKTS:-?}" "$RATE" "$BPS" "${STALLS:-?}" "${STARV:-?}" "${P95:-?}" "${WORST:-?}" \
        "$PING" "${PS:-?}" "${STATE:-}" "$GUARD" "${OVL:-none}" "$ACKS" "$TD" "$LKBS" "$LINKEV" | tee -a "$SUMMARY"
done

echo "[*] results: $OUT (summary.txt has one line per window)"
