#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# btc-slot-probe.sh - the Wi-Fi firmware's verdict on SET_CX_POLICY commands
# that carry the slot table, per slot-TLV encoding.
#
# Needs the patch-0007 rtw89 build (module parameters btc_slot_fmt,
# btc_slot_fver, btc_slot_order7; debug messages compiled in). Each step
# sets the encoding, which forces every slot to be re-sent with the next
# policy; the kernel log then pairs each command's length ("policy type/len")
# with the firmware's done-ack ("class: 16, func: 3, ret: N", 0 = accepted).
# Commands of 11 bytes are TDMA-only; longer ones carry slots.
#
# A step is FMT:FVER:ORDER7 (FMT 1 = one 2-byte-header TLV per slot, as the
# stock driver sends; 7 = one 3-byte-header TLV for all slots; FVER -1 =
# btc_ver::fcxslots; ORDER7 Y = slot fields in the v7 order).
#
# Usage (Wi-Fi associated, A2DP playing):
#   sudo bash scripts/btc-slot-probe.sh [-d SECONDS] [STEP...]
set -u
DUR=15
while getopts "d:" o; do case $o in d) DUR=$OPTARG ;; *) exit 2 ;; esac; done
shift $((OPTIND - 1))
[ $# -gt 0 ] || set -- 1:-1:N 7:-1:N 7:7:N 7:7:Y 7:4:N 7:4:Y 1:7:N 1:4:N 7:2:N 7:3:N 7:5:N 7:6:N 1:-1:N
[ "$(id -u)" -eq 0 ] || { echo "[FAIL] run with sudo" >&2; exit 1; }
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1
P=/sys/module/rtw89_core/parameters
for k in btc_slot_fmt btc_slot_fver btc_slot_order7 debug_mask; do
    [ -w "$P/$k" ] || { echo "[FAIL] needs the patch-0007 build ($k missing)" >&2; exit 1; }
done
BTC=/sys/kernel/debug/rtw89/btc_info
case $(journalctl -k -b --no-pager | grep -E 'rtw89: debugfs dir created|failed to create debugfs dir' | tail -1) in
    *"dir created"*) ;; *) BTC=/nonexistent ;;
esac
OUT="data/btc-slot-probe-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT" || exit 1
MASK0=$(cat "$P/debug_mask")
restore() {
    echo 0 > "$P/btc_slot_fmt"; echo -1 > "$P/btc_slot_fver"; echo N > "$P/btc_slot_order7"
    echo "$MASK0" > "$P/debug_mask"
    [ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER": "$OUT"
}
trap restore EXIT
cat "$BTC" > "$OUT/btc_before.txt" 2>/dev/null
iw dev "$(iw dev | awk '$1 == "Interface" { print $2; exit }')" link > "$OUT/wifi.txt" 2>&1
echo 0x3000 > "$P/debug_mask"
: > "$OUT/steps.txt"
n=0
for st in "$@"; do
    n=$((n + 1))
    IFS=: read -r fm fv o7 <<< "$st"
    T0=$(date +%s)
    echo "$fm" > "$P/btc_slot_fmt"; echo "$fv" > "$P/btc_slot_fver"; echo "$o7" > "$P/btc_slot_order7"
    sleep "$DUR"
    K="$OUT/kernel_$(printf %02d "$n")_$fm-$fv-$o7.txt"
    journalctl -k --since "@$T0" --no-pager > "$K" 2>&1
    # Pair each command length with the next done-ack for class 16 func 3.
    PAIRS=$(awk '/policy type\/len:/ { split($NF, a, "/"); len = a[2] }
                 /class: 16, func: 3, ret:/ { r = $0; sub(/.*ret: /, "", r); sub(/[^0-9].*/, "", r); print (len ? len : "?") "B:ret" r; len = "" }' "$K" | sort | uniq -c | awk '{ printf "%s x%s  ", $2, $1 }')
    printf "%02d fmt=%s fver=%s order7=%s | %s\n" "$n" "$fm" "$fv" "$o7" "${PAIRS:-no policy sent}" | tee -a "$OUT/steps.txt"
done
cat "$BTC" > "$OUT/btc_after.txt" 2>/dev/null
echo "[*] results: $OUT"
