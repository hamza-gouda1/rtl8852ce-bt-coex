# Upstreaming Status — `linux-wireless` (`rtw89`)

This document tracks how the `rtl8852ce-bt-coex` patch series (`0001`–`0007`
against Linux `7.0.13`) maps onto mainline `rtw89` (`v7.3-rc1` / `rtw-next`)
and documents the remaining verification steps for the upstream RFC.

## Patch Series Classification

| Patch | Scope & Purpose | Mainline `v7.3+` Status | Notes |
|---|---|---|---|
| `0001` | Out-of-tree debugfs fallback when `CONFIG_CFG80211_DEBUGFS=n` | Out-of-tree only | Diagnostic telemetry access on kernels like liquorix |
| `0002` | `btc_policy_override` / `btc_w1_dur_ms` module params | Out-of-tree only | Runtime A2DP policy experimentation |
| `0003` | Skip length-mismatched MREG report in `_chk_btc_report()` + TDMA knobs | Mixed (`_chk_btc_report` fix is upstream-relevant for `< 7.3`; knobs out-of-tree) | Mainline `v7.3-rc1` sets `.fcxmreg = 2` for `0.27.97.0+`, addressing the MREG size mismatch directly |
| `0004` | Remove `/sys/kernel/debug/rtw89` on driver unload | Out-of-tree only | Fixes `0001` reload use-after-free oops |
| `0005` | RTL8852C `0.27.97.0+` `.fcxtdma = 4` (v7 3-byte TLV header, version 4) | **Superseded upstream in `v7.3-rc1`** | Mainline adds `{RTL8852C, 0.27.97.0}` and `{RTL8852C, 0.27.130.1}` with `.fcxtdma = 4, .fcxslots = 2` |
| `0006` | `BTC_WIDLE` A2DP policy: `AUTO_TD20B1` -> `PAUTO_TD50B1` | **Active upstream RFC candidate** | Still `BTC_CXP_AUTO_TD20B1` in `rtw-next` (`8b29fd95e2d3`) |
| `0007` | Slot-table TLV diagnostic knobs (`btc_slot_*`) | Diagnostic only (superseded by `.fcxslots = 2` in `v7.3-rc1`) | Confirms firmware accepts 3-byte TLV header version 2 (`12 B` / `165 B`, `ret 0`) |

## Mainline `v7.3-rc1` `ver_defs` Reference

Inspection of `rtw-next` (`coex.c` at commit `8b29fd95e2d3`, 2026-11-23)
confirms that mainline Linux `v7.3-rc1+` already carries RTL8852C `ver_defs`
entries for firmware `0.27.97.0` and `0.27.130.1` with:

- `.fcxtdma = 4` (3-byte TLV header with version 4 + 8-byte TDMA struct — the exact encoding isolated by patch `0005`)
- `.fcxslots = 2` (3-byte TLV header with version 2, `{dur, cxtype, cxtbl}` slot layout — matching the accepted encoding found with patch `0007`)
- `.fcxmreg = 2` (matching the longer MREG firmware report that caused `len-mismatch` under `.fcxmreg = 1`)

### Why `.fcxslots = 2` Matters Alongside Patch `0006`

On `7.0.13` (`0001`–`0007`, where `.fcxslots = 1` remains default), switching
`W1` duration between `20 ms` (`AUTO_TD20B1` / `PAUTO_TDW1B1`) and `50 ms`
(`PAUTO_TD50B1`) causes `_append_slot()` to attach a `fcxslots = 1` slot TLV
to `SET_CX_POLICY`. Live 2.4 GHz testing on `2026-12-07` (`data/link-soak-20261207-025059`)
confirmed that firmware `0.27.129.4` refuses that combined command
(`dm_error_map:0x100` `BTC_DCNT_TDMA_NONSYNC`), whereas a `20 ms`-only switch
(`1282`) sends a TDMA-only command and syncs cleanly (`dm_error_map:0x0`).
Mainline `v7.3+` avoids this because `.fcxslots = 2` encodes slot TLVs in the
accepted version-2 layout.

## Standalone Upstream RFC Patch (`0006`)

The upstream-targeted RFC patch is maintained separately from the `7.0.13`
series so it applies cleanly to `rtw-next` with zero dependencies on `0001`–`0005`
or `0007`:

- Patch file: [`patches/upstream/0001-wifi-rtw89-coex-use-PS-TDMA-for-A2DP-while-Wi-Fi-is-idle.patch`](../patches/upstream/0001-wifi-rtw89-coex-use-PS-TDMA-for-A2DP-while-Wi-Fi-is-idle.patch)
- Verified against `rtw-next` `coex.c` (`git apply --check`: clean) and `checkpatch.pl --strict --no-tree` (`0 errors, 0 warnings, 0 checks`).

### Maintainer Design Questions for `[PATCH RFC]`

1. **Global vs chip-gated `_action_bt_a2dp()`:** `_action_bt_a2dp()` is shared
   across `rtw89` chipsets (`8852A`, `8852B`, `8852C`, `8851B`, `8922A`), while
   reason-7 deauthentication was observed on `RTL8852CE` (`WL_FW 0.27.129.4`).
   Note that sibling actions `_action_bt_a2dp_hid()` (`BTC_CXP_PAUTO_TDW1B1`)
   and `_action_bt_a2dp_pan()` (`BTC_CXP_PAUTO2_TD2080`) already use PS-TDMA for
   `BTC_WIDLE`. Maintainers may advise whether to keep the change global or
   scope it to `RTL8852C` / shared-antenna devices.
2. **WL slot duration (`50 ms` vs `20 ms`):** `PAUTO_TD50B1` (`50 ms` WL / up
   to `250 ms` BT) carried `100%` A2DP and full `25 Mbit/s` UDP load with `0`
   stalls in 2.4 GHz tests (`PAUTO_TD20B1` had `1–2` stalls and slightly lower
   load in one window). Confirm whether `PAUTO_TD50B1` or `PAUTO_TD20B1` is
   preferred for idle power draw across other `rtw89` SKUs.

## Pre-Submission Strict 2.4 GHz AP Checklist

Before dropping the `RFC` prefix, verify on a strict 2.4 GHz AP that
reproduces the reason-7 deauthentication under `AUTO_TD20B1`:

1. **Pitfall guard:** Do **not** run periodic `ping` during unloaded `BTC_WIDLE`
   windows — a 2 Hz or 5 Hz ping can push `rtw89` out of `BTC_WIDLE` into
   `PAUTO_TDW1B1` (`1539`). Use `-P` (`--no-ping`) in `coex-aba.sh` / `link-soak.sh`:

   ```bash
   sudo bash scripts/coex-aba.sh -r -P -d 30 off assoc-td20 off assoc off assoc-td20 off assoc off
   sudo bash scripts/coex-aba.sh -r -d 15 -l udp -L 25 off assoc-v3 off assoc off assoc-v3 off assoc off
   ```

2. Confirm `btc_after.txt` in `assoc` shows `[WL Status] ... busy=0` and
   `PAUTO_TD50B1` (`1536`) with `0` link events while `assoc-td20` (`1282`)
   reproduces deauth reason 7 on the same AP.
3. Boot a mainline `v7.3+` kernel on RTL8852CE hardware and verify
   `fcxtdma[4/4]`, `fcxslots[2/2]`, and `rx_flow_ctrl:1` in `btc_info`.

## Submission Command (`get_maintainer.pl` / `git send-email`)

Recipients from `MAINTAINERS` (`REALTEK WIRELESS DRIVER (rtw89)`):

- `To: Ping-Ke Shih <pkshih@realtek.com>`
- `Cc: linux-wireless@vger.kernel.org`

```bash
git clone --depth 1 -b rtw-next https://github.com/pkshih/rtw.git /tmp/rtw-next
git -C /tmp/rtw-next apply --check patches/upstream/0001-wifi-rtw89-coex-use-PS-TDMA-for-A2DP-while-Wi-Fi-is-idle.patch
git send-email --dry-run \
  --to="Ping-Ke Shih <pkshih@realtek.com>" \
  --cc=linux-wireless@vger.kernel.org \
  patches/upstream/0001-wifi-rtw89-coex-use-PS-TDMA-for-A2DP-while-Wi-Fi-is-idle.patch
```
