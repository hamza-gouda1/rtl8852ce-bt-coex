# Root Cause — RTL8852CE Firmware Coexistence

**Status (2026-11-22).** The failing link is identified and measured: the
Wi-Fi firmware refuses every coexistence policy command the stock rtw89
sends for RTL8852C, so time-division (TDMA) never runs. Patch 0005 sends the
one encoding the firmware accepts, and the firmware then runs the commanded
TDMA. That exposes a second fault: for A2DP with Wi-Fi idle the driver picks
TDMA without the power-save handshake, and a campus AP then dropped the
laptop every 8-9 s. Patch 0006 picks the PS-TDMA variant. Under a 25 Mbit/s
load, where the stock driver delivered 0-27% of the Wi-Fi-off A2DP rate
(three APs, 2.4 and 5 GHz), patch 0005 delivered 100% on 5 GHz and the
PS-TDMA policies 98-100% on 2.4 GHz, with the link up. The 0006 build
selects the PS-TDMA idle policy (firmware readback, 23 Nov); on the AP that
dropped the station it is **not yet verified**.
Evidence: [MEASUREMENTS.md](MEASUREMENTS.md#why-time-division-never-ran-2026-11-22).

**Upstream (source reading, 2026-11-23, not run).** Mainline Linux has RTL8852C
`ver_defs` entries for firmware `0.27.97.0` and `0.27.130.1` since
**v7.3-rc1**, with `.fcxtdma = 4` (the TDMA encoding patch 0005 found),
`.fcxslots = 2` (the slot encoding found on 23 Nov, sent in the
`{dur, cxtype, cxtbl}` field order), and `.fcxmreg = 2` (matching the longer
MREG firmware report). So on a v7.3+ kernel with this firmware the stock
driver should get both commands accepted without patches 0005/0007; this was
not tested here (the laptop runs 7.0.13). The idle A2DP policy is still
`AUTO_TD20B1` in the `rtw-next` tree (`8b29fd95e2d3`), so patch 0006 is
staged as a standalone upstream RFC (see [UPSTREAMING.md](UPSTREAMING.md)).

## Hardware topology

The RTL8852CE is a combo card: Wi-Fi on PCIe (`rtw89_8852ce`), Bluetooth on USB
(`btusb`, Realtek BT core, Foxconn 0489:e122 on ASUS TUF). Both halves share one
antenna pair (btc_info: `type:shared`), so coexistence matters on 5 GHz
too: the stock driver starved A2DP there as well. Coordination happens over an inter-firmware
mailbox: the Wi-Fi firmware's coexistence driver (BTC) exchanges H2C/C2H
messages with the BT firmware, negotiates time-division (TDMA) policies, and —
critically — tells the BT side which channels to avoid (AFH).

## How we got visibility

The stock driver builds without debugfs on kernels lacking
`CONFIG_CFG80211_DEBUGFS` (liquorix). Patch 0001 makes the debugfs tree build
and mount anyway; the result is `/sys/kernel/debug/rtw89/btc_info`, a full dump
of the coexistence engine: protocol versions, link state, TDMA slot tables,
mailbox statistics, AFH maps.

## The failure chain, as measured on 2026-11-22

1. **The firmware refuses the policy command.** Every `SET_CX_POLICY` H2C
   (class 0x10, func 3) the stock driver sends is answered with done-ack
   return code 3: 17 of 17 on WL firmware 0.27.125.0 and 18 of 18 on
   0.27.129.4, across three policies and both command sizes. In the same
   windows every other H2C sent (`SET_REPORT_EN` included) returned 0.
   The whole-table `SET_SLOT_TABLE` (func 1), sent only at init, is
   refused as well (37 of 37 on 23 Nov), so no driver slot table ever
   reaches the firmware.
2. **So TDMA never runs.** With the firmware TDMA report enabled (`btc_rpt_wl_all`,
   `rpt_map=0x75`/`0x77`), all 22 snapshots recorded while associated (9 in
   `coex-aba-20261122-020058` and 13 across `btc-h2c-ack-20261122-020643..021108`)
   read `type:0, rx_flow_ctrl:0` while the driver commanded PS-TDMA, and the
   NULL-STA report showed 0 null frames sent. Coexistence on the shared antenna
   is left to per-packet PTA arbitration, with nothing reserving air time for
   Bluetooth or holding the AP's downlink.
3. **The cause is the encoding.** rtw89 encodes the 8852C TDMA policy as v3
   (2-byte TLV header, version-prefixed 12-byte body). The firmware reports
   its TDMA struct as version 4 and accepts only the 3-byte TLV header with a
   version byte of 4 and the bare 8-byte struct (two independent sweeps; the
   firmware report then follows the commanded policy field by field). Patch
   0005 makes that the driver default.
4. **Once TDMA runs, the idle policy drops the link.** For A2DP with
   Wi-Fi rated idle, rtw89 picks `AUTO_TD20B1`: 20 ms of Wi-Fi per up to
   250 ms of BT without the null-frame power-save handshake, so the AP is
   never told the station is away. On a campus 2.4 GHz AP the station was
   deauthenticated (reason 7) 8-9 s after every association with patch
   0005, and never with the stock encoding. The stock driver hides this
   bug only because the firmware refuses the policy. Patch 0006 uses
   `PAUTO_TD50B1`, the same slot scheme with the handshake.
5. **Measured effect, under a 25 Mbit/s Wi-Fi load:** stock 0-27% of the
   Wi-Fi-off A2DP rate (9 windows, three APs, 2.4 and 5 GHz). Patches on
   5 GHz: 100% in 4 of 4 windows (0005 and the 0006 build), load carried,
   no link events. PS-TDMA on
   2.4 GHz (hotspot, policy forced at runtime): 98-100% in 5 windows, load
   carried, ping 60-101 ms, no link events. Without load, a phone hotspot
   gave stock 68% / 90% and patch 0005 100% / 100%.
6. **Remaining open / out-of-tree coupling:** patch 0006 on the exact 22 Nov
   campus AP that deauthenticated the station, and booting a mainline `v7.3+`
   kernel on this hardware. On `7.0.13` (`0001`–`0007`), `fcxslots = 1` stays
   active, so the driver's slot table is still refused: live 2.4 GHz testing on
   `2026-12-07` (`data/link-soak-20261207-025059`) confirmed that changing `W1`
   slot duration (`20 ms <-> 50 ms`) causes `_append_slot()` to attach a refused
   `fcxslots = 1` slot TLV (`dm_error_map:0x100` `BTC_DCNT_TDMA_NONSYNC`), which
   is why mainline `v7.3+` pairing `.fcxtdma = 4` with `.fcxslots = 2` is
   important for `PAUTO_TD50B1`.

## Earlier observations, superseded

These came from btc_info dumps before patch 0003 and are kept for the
record, with what they turned out to mean:

- *"BT firmware reports coex version 0 (desired 7)"* and *"control H2Cs
  unsupported"* (`fcxbtver[0/1]`, `fcxbtafh[0/2]`, ...): a driver parsing
  artifact. Every MREG report has the wrong length (`len-mismatch: 0x80`)
  and `_parse_btc_report()` discarded every report behind it in the same
  C2H. With patch 0003 the dump reads `BT_FW_coex:7 (Match)`,
  `fcxbtver[1/1]`, `fcxbtafh[2/2]`. The value is only displayed, never acted
  on. The BT-WL firmware link itself works (BT info reports arrive, mailbox
  `send_fail:0`).
- *"The Wi-Fi-side AFH report stays empty"*: the same dropped BT_AFH report;
  with patch 0003 the map is populated.
- *"TDMA version mismatch, firmware v4 vs driver v3"* (`fcxtdma[4/3]`): this
  one was real and is the root cause above. The all-zero TDMA in the old
  dumps, however, was a stale init value: the TDMA report was never enabled
  on this chip before `btc_rpt_wl_all`.
- *"~50% of A2DP mailbox messages NACKed"*: still observed; its meaning is
  not established.

## Why audio stutters (historical & bounded context)

The initial 600-second capture contained 37,149 ACL frames and 488 delivery
gaps over 50 ms, totaling 74 seconds of gaps. These host-level delivery gaps
measure transport timing, rather than directly measuring audible silence or
RF collisions.

Selecting the BT-exclusive policy increased the stall rate from 1.68 to 3.18
per second, while a PS-TDMA variant reduced it to 1.28. That comparison can
no longer be counted as evidence: the module installed since 2026-09-17
19:14 has no `btc_policy_override` parameter (the 0002 build was never
copied in by the old `swap-modules.sh`), the test script ignored write
errors, and the September journal is gone. And since the firmware refuses
every policy command (above), no policy choice could have reached the
firmware's TDMA anyway.

The [controlled SBC rerun](MEASUREMENTS.md#controlled-sbc-rerun-2026-11-08)
kept the codec and requested load fixed, but both classifications already had
zero measured Wi-Fi overlap in the live link maps. It could not isolate the
workaround's effect. Additional hardware and a test that produces distinct
live maps are needed to test that causal explanation.

## Optional userspace AFH workaround (historical & bounded context)

BT controllers accept their channel-avoidance map directly from the host via a
standard HCI command — `Set AFH Host Channel Classification` (OGF 0x03, OCF
0x003F, 10-byte channel bitmask) — no vendor mailbox required. Mapping the live
Wi-Fi frequency to BT channels (`f = 2402 + n MHz`) and masking that block
supplies an additional channel-avoidance hint to the Bluetooth controller.
The combined AFH/AAC workaround was validated on one laptop. The controlled
rerun leaves the guard's independent contribution unresolved.

Bit polarity matters: in the 80-bit map, **1 = usable ("unknown"), 0 = bad**,
bit 79 is reserved, and at least 20 channels must stay usable. The v0.1 test
script had this inverted (fixed in v1.0).

The permanent implementation is `scripts/bt-afh-guard`, a systemd service that
tracks the live Wi-Fi center frequency and width and re-programs the map on
every change and controller reset. `scripts/afh-test2.sh` remains as the A/B
experiment. Results and validation: [`SOLUTION.md`](SOLUTION.md).
