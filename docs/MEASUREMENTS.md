# Measurements

The initial measurements used a single ASUS TUF Gaming F16 (FX608JHR, Foxconn
RTL8852CE), Ubuntu 24.04, liquorix 7.0.13, Soundcore P40i earbuds (A2DP,
SBC-XQ ~456 kbps), 2.4 GHz-only networks. Stall = ACL delivery gap > 50 ms.

## Environment facts (btc_info telemetry, 121 samples / 10 min)

> **Retrospective note (22 Nov breakthrough):** This pre-fix snapshot table
> reflects two driver-side parser artifacts identified later: `BT FW coex: 0`
> and `AFH map: empty` were caused by an MREG report length mismatch dropping
> subsequent C2H reports (fixed in patch `0003`; firmware actually reports
> `7/7` and a populated AFH map). Only `fcxtdma: 4/3` and `A2DP mailbox`
> NACKs reflected the real underlying failure.

| Field | Value |
|---|---|
| Coex driver version | 9.0.0 |
| Wi-Fi FW coex | 7.12.0 (Match) |
| BT FW coex | **0 (parser artifact from MREG drop; actual FW value is 7)** — 121/121 samples |
| AFH map | **empty (dropped behind MREG bug; actual FW report populated)** — 121/121 samples |
| fcxbtcrpt / fcxtdma | 4/4 ✓, 4/3 (fw4 vs drv3 mismatch) |
| fcxslots/fcxcysta/fcxstep/fcxbtafh/... | **0** (unsupported by Wi-Fi FW) |
| A2DP mailbox | NACKs 2,565 → 41,154 over capture (53.4% of 77,087 cumulative tx) |
| Active TDMA policy | `AUTO_TD20B1` (driver desired; FW actually stayed `type:0` because `SET_CX_POLICY` returned `ret 3`) |

## Phase-1 baseline (600 s, Wi-Fi idle-ish, 37,149 ACL frames)

| Metric | Value |
|---|---|
| Stalls > 50 ms | 488 |
| Accumulated starvation | 74.0 s (12.3% of wall time) |
| Worst gap | 541.9 ms |
| HCI anomalies (disconnects/mode changes) | 0 |

## Coex policy A/B (5 × 50 s, `btc_policy_override`, stock FW encoding)

> **Retrospective note:** On this unpatched build (`fcxtdma` drv=3 vs fw=4),
> every `SET_CX_POLICY` H2C was refused by Wi-Fi firmware with `ret 3`, so
> none of these overrides actually changed firmware TDMA state (all windows
> remained `type:0` underneath). Saved for historical completeness; see the
> 22 Nov and 2026-12-07 sections below for verified post-patch results.

| Phase | Policy | stalls/s | starved s | max gap |
|---|---|---:|---:|---:|
| 1 | auto (baseline) | 1.68 | 7.00 | 283 ms |
| 2 | `AUTO_TDW1B1`, W1=5 ms | 2.22 | 10.67 | 333 ms |
| 3 | `PAUTO_TDW1B1`, W1=5 ms | **1.28** | **4.34** | **128 ms** |
| 4 | `OFF_BT` (BT exclusive) | **3.18** | 15.64 | 366 ms |
| 5 | auto (restore, control) | 1.62 | 5.99 | 283 ms |

**Reading** — BT-exclusive increased stalls and PS-TDMA reduced them in this
short comparison. The results support a coexistence investigation but do not
isolate RF collisions as the dominant mechanism. The controlled rerun below
records the limits of the causal evidence.

## v1.0 validation (bt-afh-guard active, AAC codec)

Same laptop and headphones, now on AAC. Router channel 11 / 40 MHz, signal
−68…−72 dBm. Bluetooth flow is the controller ACL TX rate, sampled every 2 s;
the AAC stream needs ~46–47 pkts/s.

| Condition | Wi-Fi load | BT flow | Audible |
|---|---|---|---|
| Wi-Fi idle | — | 46–47 pkts/s | clean |
| Ethernet primary, flood over Wi-Fi radio (40 s) | ~1.5 Mbit/s each way, 35% loss | 46 pkts/s steady | clean |
| Wi-Fi only, one download (25 s) | ~1 Mbit/s | 47 pkts/s steady | clean |
| Wi-Fi only, two parallel downloads (28 s) | up to ~6.5 Mbit/s (link max) | steady 16 s, one ~10 s counter dip during a Wi-Fi beacon-loss event | clean |

Live link AFH map (HCI Read AFH Channel Map) with the guard active:
`FF FF FF 00 00 00 00 00 00 60`, i.e. channels 0–23 and 77–78 only. It was
empty in all 121 v0.1 samples.

Still to do: repeat the 600 s `capture-10min.sh` run with the guard active, to
put a stall count next to the v0.1 baseline of 488.

## Controlled SBC rerun (2026-11-08)

On the same RTL8852CE laptop (liquorix 7.0.13-3, PipeWire 1.2.4), I used
the Soundcore P40i earbuds on SBC and a continuous synthetic pink-noise
stream. Wi-Fi stayed on 2.4 GHz, primary channel 5 with a 40 MHz channel
centered at 2422 MHz. The codec, Bluetooth link, Wi-Fi channel and route were
checked before and after each trial.

Four adjacent pairs balanced the order of two host classifications. I paused
the guard and sent each mask with HCI Set AFH Host Channel Classification.
**Open** allowed all 79 Bluetooth channels at the host level. **Restricted**
excluded channels in the Wi-Fi block with a 2 MHz margin. Each trial waited
6 s after programming the classification, then ran a 30 s ICMP load bound
to Wi-Fi and directed at the local gateway (1200-byte payload, one request
every 8 ms). I read the live link AFH map before and after each load and
counted outgoing ACL gaps at the host-to-controller interface for the earbud
connection in the middle 28 s.

| Trial | Host classification | ICMP sent / received | ACL TX packets | Gaps > 50 ms | p95 gap (ms) | Worst gap (ms) | Live channels overlapping Wi-Fi, before / after |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Open | 3393 / 2099 | 1752 | 0 | 16.378 | 17.030 | 0 / 0 |
| 2 | Restricted | 3751 / 3751 | 1752 | 0 | 16.129 | 16.773 | 0 / 0 |
| 3 | Restricted | 3751 / 3750 | 1751 | 0 | 16.129 | 16.909 | 0 / 0 |
| 4 | Open | 3749 / 3749 | 1750 | 0 | 16.316 | 17.005 | 0 / 0 |
| 5 | Restricted | 3743 / 3743 | 1754 | 2 | 16.193 | 84.151 | 0 / 0 |
| 6 | Open | 3741 / 3741 | 1750 | 0 | 16.157 | 16.954 | 0 / 0 |
| 7 | Open | 3751 / 3751 | 1751 | 0 | 16.184 | 16.939 | 0 / 0 |
| 8 | Restricted | 3750 / 3750 | 1750 | 0 | 16.114 | 16.527 | 0 / 0 |

The host commands differed, but every live link map already
excluded all measured Wi-Fi overlap in both conditions. The open condition
had 0 gaps over 50 ms in 7003 outgoing packets, and restricted had 2 in
7007. The first trial also had much lower ICMP delivery despite the same
requested pacing. These results do not isolate the effect of excluding
Wi-Fi frequencies, and the gap counts do not establish that either
classification performs better.

A separate 10 s pilot per setting applied the classification before
reconnecting the earbuds. The new links used 21 channels with the open
classification and 27 with the restricted classification. Both still had
zero Wi-Fi overlap before and after the load. This confirms that allowing
every channel in the host command did not recreate an overlapping live map
on this setup. The guard was restored after both runs.

## Guard-active capture (2026-11-21, ~02:26–02:36)

Same laptop, earbuds on AAC, guard v1.1.1 active, Wi-Fi channel 1 / 20 MHz
(block 2400–2424 MHz), signal −66 to −77 dBm across the session. This boot
had degraded radio conditions (144 `CTRL-EVENT-BEACON-LOSS`, 10 disconnects,
recurring `[RX_DCK] S1 RXDCK timeout` in the kernel log). Recorded with
`scripts/hci-acl-capture.py` (decoder-free monitor-channel recorder; btmon
aborts on this stream — see the notes below the rerun section).

| Metric (600 s A2DP playback, guard active) | Value |
|---|---:|
| TX ACL packets | 23,142 (~38.6/s; healthy AAC is ~46/s) |
| Stalls > 50 ms | **1,099** (4.7% of gaps) |
| Accumulated starvation | **204.9 s (34.2% of wall time)** |
| p95 / worst gap | 614.1 ms / 1,988.1 ms |
| Live map (verified every 60 s) | 52 ch used, **0 overlap** with Wi-Fi 2400–2424 |
| Guard rejects / flap cycling | 0 |

The live hop map had **zero Wi-Fi overlap throughout the window** — the
mechanism the guard addresses was not in play, yet the stream starved for a
third of the wall time, with stalls clustered (ten bursts, largest 276 stalls
over ~95 s) and a lower packet rate than a healthy AAC stream.

Reading:

- The guard-active capture shows that substantial stalls can occur while
  the measured live channel map has zero Wi-Fi overlap. The effect of the
  guard on that session remains unmeasured because there was no paired
  capture with the guard disabled.
- The comparison to the 488-stall baseline is **confounded** (codec SBC-XQ vs
  AAC, night, signal, radio state) and carries no guard-vs-no-guard meaning.
  The clean causal comparison is same-night paired: guard on vs guard off
  with everything else identical; it has not been run yet.

## Wi-Fi association cliff (2026-11-21, evening, new AP)

Same laptop and earbuds, now on a **different access point** ("cafe AP",
channel 4 / 20 MHz — vs. the laptop's own "test AP" on channel 1 the night
before), audio on SBC-XQ (AAC stopped winning negotiation after a Bluetooth
controller re-init; SBC-XQ is exonerated as a cause — it runs flawlessly
with Wi-Fi off). The controller's own AFH assessment masked down to 24–41
usable channels throughout. The guard kept its restricted map for
2415–2439 MHz **constant** across every window (the 30 s hold-down covers
them; its journal shows `mask unchanged` and zero overlap on every
readback), so Wi-Fi association state was the only variable.

| Window | Wi-Fi radio | TX packets | Rate | Stalls > 50 ms | Starvation |
|---|---|---:|---:|---:|---:|
| 10 s | associated | 214 | 21/s | 31 | 5.0 s |
| 10 s | **off** | 613 | 61/s | **0** | **0.0 s** |
| 15 s | off | 1,092 | 72.8/s | **0** | **0.0 s** |
| 15 s | associated | 350 | 23.3/s | 91 | 9.4 s (63%) |
| 15 s | off | 1,014 | 67.6/s | **0** | **0.0 s** |

The audible report matched the numbers: the associated windows stuttered
constantly; the Wi-Fi-off windows were clean. Toggling Wi-Fi flips the
stream between healthy and starved within seconds, in both directions,
with the AFH classification held constant. Raw capture files:
`data/association-cliff-*.txt` (`# hci-acl-tx v1` format, seconds/handle/dlen).

Reading:

- **Wi-Fi association alone reproduces the starvation.** Frequency
  avoidance is verified not to prevent it — with zero overlap confirmed,
  the affected dimension must be the shared-antenna/time-division
  coordination, consistent with the documented TDMA/protocol-version
  mismatch ([ROOT-CAUSE.md](ROOT-CAUSE.md)). This is the first controlled,
  reversible demonstration of the coexistence damage on this setup.
- It also **bounds the AFH guard**: its contribution (frequency separation,
  verified live) does not address this mechanism, and in this environment
  it cannot keep the stream usable while Wi-Fi is associated.
- Context: the previous night's guard-active capture on the channel-1 AP
  showed the same direction at lower severity (34% starvation over 600 s,
  also with verified zero overlap). The channel-4 environment is harsher.
- Limits: one laptop, one evening, one AP, SBC-XQ codec, short windows with
  monitor-side timestamps; what exactly inside "associated" does the damage
  (AP traffic, scanning, RF front-end contention) is not resolvable from
  this data. Not yet tested: 5 GHz association, the laptop's own AP in the
  daytime, a 600 s Wi-Fi-off counterpart.

## Why time-division never ran (2026-11-22)

Same laptop and earbuds (SBC-XQ), guard active with zero live overlap on
every readback. Driver: the instrumented rtw89 with patches 0001-0004 from
22 Nov 01:5x on (0003 adds a report-parser fix and diagnostic knobs, 0004
fixes the debugfs teardown), then 0001-0005. Wi-Fi firmware: distro
`rtw8852c_fw-2.bin` 0.27.125.0 until 22 Nov 02:10, then upstream 0.27.129.4
via `scripts/wifi-fw-override.sh`. Tools: `scripts/coex-aba.sh` (A/B/A
harness) and `scripts/btc-h2c-ack-probe.sh` (firmware done-ack codes with
`debug_mask` FW|BTC). Raw data: `data/coex-aba-*`, `data/btc-h2c-ack-*`
(MAC addresses masked); each run folder's `NOTE.txt` states its limits.

### Levers that do not help (cafe AP, ch 4, 21 Nov 20:04, fw 0.27.125.0)

| Window | Packets/s | Stalls > 50 ms | Starvation | Ping loss / avg |
|---|---:|---:|---:|---|
| Wi-Fi off | 67.3 | 0 | 0.0 s | - |
| associated | 8.7 | 27 | 12.0 s | 5.3% / 111 ms |
| associated, 802.11 power save on | 13.8 | 38 | 11.3 s | 5.5% / 439 ms |
| associated | 7.9 | 27 | 12.6 s | 4.0% / 38 ms |
| associated, BT ignore-WLAN-act attempted (refused) | 11.5 | 37 | 11.4 s | 2.7% / 122 ms |
| associated | 15.3 | 41 | 9.1 s | 27.9% / 554 ms |
| Wi-Fi off | 68.1 | 0 | 0.0 s | - |

- Power save on stays inside the associated range (7.9-15.3 pkt/s).
- Realtek's userspace path (`rtk_btcoex`, mailbox opcode `0xfc8f`) does not
  exist in `rtl8852cu_fw_v2`: every send was refused with HCI status 0x01
  (Unknown Command), so the ignore-WLAN-act window changed nothing.
- `rtl_bt/rtl8852cu_config.bin` is upstream's link to the 6-byte
  `rtl8761bu_config.bin` stub (`55 ab 23 87 00 00`, no entries); there is
  no config content to change.

Runs 2 and 3 (21 Nov 20:21 and 20:25) are confounded and not used: the
module reload left patch 0001's debugfs dir behind and 28 btc_info reads
oopsed the kernel (fixed by patch 0004).

### What the firmware actually reports (22 Nov, after a clean reboot)

With the report-parser fix (patch 0003), btc_info reads
`BT_FW_coex:7 (Match, desired:7)`, `BT_FW:0x1f0d7225`, `fcxbtver[1/1]`,
`fcxbtafh[2/2]` and a populated BT AFH map. The "BT coex v0 / mismatch"
reported in every earlier dump was a driver artifact: each MREG report has
the wrong length, and the parser dropped every report behind it in the same
C2H (BT_VER, BT_SCAN, BT_AFH, BT_DEVICE). Nothing in the driver acts on that
value; it was only displayed.

With the firmware's TDMA and CYCLE reports enabled (`btc_rpt_wl_all`,
`rpt_map=0x77`, TDMA report length-valid), 14 of 14 snapshots read TDMA
`type:0, rx_flow_ctrl:0` while the driver commanded `PAUTO_TDW1B1` (1539)
or other policies, and the NULL-STA report showed 0 null frames sent.
Before 22 Nov the TDMA report was never enabled on this chip, so the
all-zero TDMA in older dumps was a stale init value, not evidence.

### The firmware refuses the policy command

Firmware done-ack codes for `SET_CX_POLICY` (H2C class 0x10, func 3) and
`SET_REPORT_EN` (func 0), phone hotspot (ch 13), A2DP playing:

| Probe | WL FW | `SET_CX_POLICY` | `SET_REPORT_EN` | All done-acks with ret 0 |
|---|---|---|---|---:|
| 22 Nov 02:06:43 | 0.27.125.0 | 17 of 17 ret 3 | 4 of 4 ret 0 | 190 of 207 |
| 22 Nov 02:10:10 | 0.27.129.4 | 8 of 8 ret 3 | 4 of 4 ret 0 | 189 of 197 |
| 22 Nov 02:10:43 | 0.27.129.4 | 5 of 5 ret 3 | 4 of 4 ret 0 | 187 of 192 |
| 22 Nov 02:11:08 | 0.27.129.4 | 5 of 5 ret 3 | 4 of 4 ret 0 | 186 of 191 |

The refused commands covered three policies (0x0204, 0x0502, 0x0603) and
both sizes (14-byte TDMA-only and 230-byte TDMA + slot table), with the
TDMA version byte at 3 and 4. Every non-zero done-ack in these windows was
a `SET_CX_POLICY`. rtw89 does not define what return code 3 means.

### The encoding the firmware accepts

rtw89 knows three TDMA TLV encodings (v1: 2-byte header + 8-byte struct;
v3: 2-byte header + version-prefixed 12 bytes, used for 8852C; v7: 3-byte
header with a version byte + 8-byte struct). Sweep with `btc_tdma_fmt`,
`btc_tdma_fver`, `btc_policy_no_slot`, fw 0.27.129.4, run twice (02:13:24
and, after a reload, 02:14:38):

| Encoding | Bytes | Done-ack (run 1 / run 2) | Firmware TDMA after |
|---|---:|---|---|
| v3, version 3 (stock), with and without slot table | 14 | ret 3 x2 / x3 | type 0 |
| v1 | 10 | ret 3 x3 / x3 | type 0 |
| v7 header, version 3 | 11 | ret 3 x2 / x1 | type 0 |
| **v7 header, version 4** | **11** | **ret 0 x3 / x3** | **type 2, rx flow ctrl 1** |
| v3, version 4 | 14 | ret 3 x1 / x1 | (keeps last accepted) |

After an accepted command the firmware report follows the commanded policy
field by field: 1539 (`PAUTO_TDW1B1`) gives `type:2, rx_flow_ctrl:1,
tx_pause:1`; 1282 (`AUTO_TD20B1`) gives `type:2, rx_flow_ctrl:0`. A refused
command leaves the last accepted TDMA running; a driver reload (firmware
download) resets it to type 0.

Patch 0005 makes this the driver default (`fcxtdma = 4` for the RTL8852C
0.27.57+ entry, v7 header with version 4, version-4 TDMA report parsed).
Verification, 22 Nov 02:26:59, build otree-dbg-0005, no knobs set:

| Step | Bytes | Done-ack | Firmware TDMA |
|---|---:|---|---|
| build default | 11 | ret 0 x1 | type 2, rx flow ctrl 1 (1539) |
| stock encoding forced (`btc_tdma_fmt=3 btc_tdma_fver=3`) | 14 | ret 3 x2 | unchanged |
| build default | 11 | ret 0 x3 | type 2, rx flow ctrl 0 (1282) |

btc_info then reads `fcxtdma[4/4]` (previously `[4/3]`).

### Effect on A2DP delivery: phone hotspot (mild cliff)

22 Nov 02:36, phone hotspot (ch 13 / 20 MHz), build
otree-dbg-0005, WL FW 0.27.129.4, SBC-XQ, guard active with 0 live overlap.
`coex-aba.sh -r off assoc-v3 off assoc off assoc-v3 off assoc off`: the
stock encoding (`assoc-v3`) and the patch-0005 default (`assoc`) alternate,
each after a Wi-Fi-off window that sets the next window's encoding before
the reconnect; the firmware TDMA state is read back in every window.

| Window | Firmware TDMA (readback) | Delivered | vs Wi-Fi off | ACL packet sizes | Ping loss / avg |
|---|---|---:|---:|---|---|
| Wi-Fi off | - | 65.1 kB/s | 100% | 521 B only | - |
| stock encoding | type 0 (refused x35) | **44.5 kB/s** | **68%** | 561-677 B | 0% / 8.9 ms |
| Wi-Fi off | - | 65.2 kB/s | 100% | 521 B only | - |
| patch 0005 | type 2 (accepted x3) | **65.1 kB/s** | **100%** | 521 B only | 0% / 71.9 ms |
| Wi-Fi off | - | 65.2 kB/s | 100% | 521 B only | - |
| stock encoding | type 0 (refused x36) | **58.8 kB/s** | **90%** | 521-673 B | 0% / 10.4 ms |
| Wi-Fi off | - | 63.7 kB/s | 98% | recovering | - |
| patch 0005 | type 2 (accepted x5) | **65.0 kB/s** | **100%** | 521 B only | 0% / 31.1 ms |
| Wi-Fi off | - | 65.1 kB/s | 100% | 521 B only | - |

Delivered bytes per second on the A2DP handle is the metric here: in the
stock windows the encoder changed its packet size while the sink fell
behind, so packets/s and the > 50 ms stall count (1 and 8) understate the
deficit. Reading:

- On this AP the stock driver under-delivers A2DP by 10-32% while
  associated; with patch 0005 delivery equals the Wi-Fi-off level in both
  windows, with the firmware's TDMA verified on.
- PS-TDMA costs Wi-Fi latency: ping RTT 31-72 ms against 9-10 ms, no loss.
  Throughput was not measured.
- Limits: one AP with a mild cliff, two windows per condition, 15 s each.
  It does not show the effect on the hostile AP of the association-cliff
  measurement (21-23 pkt/s, 63% starvation).

### Under Wi-Fi load: campus AP and hotspot (22 Nov afternoon)

`coex-aba.sh -l udp -L 25` keeps a 25 Mbit/s UDP stream to the gateway's
discard port running through every associated capture (Wi-Fi transmit;
the summary records the load actually carried), and its last column counts
link events (deauthentication, disassociation, auth timeout,
reassociation) during the capture. A window with link events is not a
valid "associated" condition, whatever its audio score. Build
otree-dbg-0005, WL FW 0.27.129.4, guard active in every run. Delivered
audio is compared with the run's own Wi-Fi-off windows (65.1 kB/s).

**Stock encoding under load: the severe cliff reproduces.**

| Run | AP | Stock windows (delivered, vs Wi-Fi off) | BT starved per 15 s | Link events |
|---|---|---|---|---:|
| 13:35 | campus, 2.4 GHz ch 6 | 10.4 kB/s (16%), 5.4 kB/s (8%) | 10.2 s, 10.4 s | 0 |
| 13:41 | campus, 2.4 GHz ch 6 | 5.1 kB/s (8%), 6.6 kB/s (10%) | 9.3 s, 9.8 s | 0 |
| 14:40 | campus, **5 GHz** ch 36 | 0 packets (0%), 4.8 kB/s (7%) | no packets at all, 11.9 s | 0 |
| 15:15 | campus, **5 GHz** ch 36 | 0 packets (0%), 0 packets (0%) | no packets at all (both) | 0 |
| 14:51 | hotspot, 2.4 GHz ch 1 | 17.4 kB/s (27%) | 9.0 s | 0 |

The load was carried in full (3.1-3.3 MB/s) in every stock window. The
cliff is as deep as the hostile-AP measurement (21-23 pkt/s), and it is
**not 2.4-GHz-only**: on 5 GHz the stock driver lost the A2DP stream
almost entirely. Without load the same campus 2.4 GHz AP gave only a mild
cliff (87% / 96%, run 12:51).

**Patch 0005 alone, 2.4 GHz campus AP: the link dies.** In three of four
patch-0005 windows the AP deauthenticated the laptop (reason 7, class 3
frame from a non-associated station) 8-9 s after each association; in
the fourth the laptop could not re-associate within 40 s. Audio scored
100% only because Wi-Fi carried nothing (load 0 kB/s, ping 100% loss).
The deauthentications continued every 8-9 s after the run with no load at
all. The firmware was running the driver's choice for A2DP with Wi-Fi
rated idle, `AUTO_TD20B1` (policy 1282): a 20 ms Wi-Fi slot per up to
250 ms of BT, `rx_flow_ctrl 0`, i.e. TDMA **without** the null-frame
power-save handshake, so the AP is never told the station is away. The
stock encoding on the same AP never ran TDMA (refused) and saw no
deauthentication. One patch-0005 window of the unloaded 12:51 run was
lost the same way.

**Patch 0005 on 5 GHz under load: passes** (run 14:40). Both windows
65.1 kB/s (100%), 0 stalls > 50 ms, 0 s starvation, load 3293 / 3287 kB/s,
ping 11 / 1.2 ms, 0 link events. Repeated on the installed 0006 build
(run 15:15, same AP; 0006 does not change the 5 GHz path): both windows
65.1 kB/s, 0 stalls, load 3288 / 3274 kB/s, ping 2.5 / 1.5 ms, 0 link
events, while both stock windows carried no A2DP packets at all. Without
load on the same AP (run 15:19) both drivers delivered 99-100% with ping
under 1.3 ms: on 5 GHz the cliff appears only with Wi-Fi traffic. The driver runs action `WL_5G` with
policy `OFF_EQ0` (TDMA off, equal-priority tables), which the firmware
accepts with 0005 and refuses without it.

**PS-TDMA policies on 2.4 GHz under load: pass** (run 14:51, hotspot,
forced through patch 0002's `btc_policy_override`):

| Window | Policy (readback) | Delivered | Stalls > 50 ms | Load carried | Ping avg | Link events |
|---|---|---:|---:|---:|---:|---:|
| stock encoding | refused, type 0 | 17.4 kB/s (27%) | 37 | 3277 kB/s | 21 ms | 0 |
| PAUTO_TD20B1 | 1538, rxfl 1 | 64.4 kB/s (99%) | 1 | 2635 kB/s | 101 ms | 0 |
| PAUTO_TD50B1 | 1536, rxfl 1 | 65.1 kB/s (100%) | 0 | 3204 kB/s | 70 ms | 0 |
| driver's choice | PAUTO_TDW1B1 1539, rxfl 1 | 65.1 kB/s (100%) | 0 | 3291 kB/s | 61 ms | 0 |
| PAUTO_TD20B1 | 1538, rxfl 1 | 63.9 kB/s (98%) | 2 | 3338 kB/s | 60 ms | 0 |
| PAUTO_TD50B1 | 1536, rxfl 1 | 65.1 kB/s (100%) | 0 | 3280 kB/s | 76 ms | 0 |

Under load the driver itself rates Wi-Fi busy and picks the PS variant
`PAUTO_TDW1B1`, which passes. The failure above is the **idle** branch.
Without load on the same hotspot (run 14:57) the driver's idle choice
(`AUTO_TD20B1`) and forced `PAUTO_TD50B1` both delivered 100% with 0
link events, ping 11-30 ms and 31-51 ms: the hotspot tolerates the
handshake-less policy, so it cannot reproduce the campus
deauthentication.

**Patch 0006** makes the idle branch use `PAUTO_TD50B1`, the variant
with 0 stalls and the full load in both loaded windows. It is built but
**not yet verified as a build**: every PS-TDMA number above comes from
the 0005 build with the policy forced at runtime.

### Patch 0006 build on 2.4 GHz (23 Nov, campus AP ch 9)

Build otree-dbg-0006 (patches 0001-0006), WL FW 0.27.129.4, a different
campus AP on 2.4 GHz ch 9 (2452 MHz, -49..-54 dBm), no load.

- **The build selects the PS-TDMA idle policy.** In the 0006-default
  window of `coex-aba.sh -r off assoc-td20 off assoc off assoc-td20 off`
  the firmware readback ends at `PAUTO_TD50B1` (1536, rx flow ctrl 1);
  delivery 65.2 kB/s (100%), 0 stalls, ping 43 ms, 0 link events. Until
  now this policy had only been forced at runtime.
- **This AP tolerates the old idle policy while associated.** With
  `AUTO_TD20B1` forced (`assoc-td20`, 1282, what patch 0005 runs when
  Wi-Fi is idle): 65.1 kB/s, ping 15 ms, 0 link events in the window, and
  0 link events in two 90 s steady-link blocks of `scripts/link-soak.sh`
  (ping 20-30 ms, 0% loss), next to two blocks with the driver's own
  choice (also 0). So this AP does not reproduce the 22 Nov
  deauthentication and cannot test 0006's fix.
- **Reconnecting under the old policy struggled.** Both reconnects with
  1282 forced hit authentication timeouts and the second did not
  re-associate within 40 s (run stopped); the one 0006 reconnect
  succeeded first time. One sample each; the override also applies the
  no-handshake policy while connecting, which patch 0005 does with
  `AUTO_TDW1B1`.

### The slot table (23 Nov)

Build otree-dbg-0007 (0006 plus slot-TLV knobs, patch 0007; defaults
unchanged), WL FW 0.27.129.4, campus AP 2.4 GHz ch 9, A2DP playing.

- **The refused policy commands are the slot TLVs.** Pairing each
  `SET_CX_POLICY` length with its done-ack (`scripts/btc-slot-probe.sh`):
  in the stock layout (a 2-byte TLV per slot, version 1) single-slot
  commands (12 B) and the full table (216 B) are refused; TDMA-only
  commands (11 B) are accepted.
- **`SET_SLOT_TABLE` is refused too.** The whole table the driver sends at
  every init (func 1) came back ret 3 in 37 of 37 cases on this boot. The
  stock driver therefore never gets a slot table into this firmware; TDMA
  runs on the firmware's own slot defaults. (This corrects the earlier
  "every other H2C returned 0", which held for the windows measured then,
  where no `SET_SLOT_TABLE` was sent.)
- **One encoding is accepted:** a single TLV with the 3-byte header
  `{type, ver, len}` and **version 2** (12 B x3 and 165 B, ret 0). The
  same header with versions 1, 3, 4, 5, 6 and 7, and the stock layout with
  versions 4 and 7, are refused.
- **Its field order is not determined by measurement.** Version 2 is
  accepted with either `{dur, cxtbl, cxtype}` or `{dur, cxtype, cxtbl}`.
  Upstream rtw89 (v7.3+, `.fcxslots = 2` for firmware 0.27.97+) stores and
  sends version-2 slots as `{dur, cxtype, cxtbl}` (source reading,
  23 Nov). A 4-step A/B with the
  link held up under a 10 Mbit/s load (`scripts/btc-slot-ab.sh`) gave
  A2DP 100% in every step; the load carried (646 / 1213 vs 1388 / 1298
  kB/s) did not separate the orders, and one step included a roam. Sending
  a table whose fields the firmware reads in the wrong order could install
  wrong coexistence tables, so no slot encoding change is proposed.

### Live 2.4 GHz 40 MHz verification on hardened `0006` + `0007` build (2026-12-07)

Linux `7.0.13-3-liquorix-amd64`, WL FW `0.27.129.4`, build `otree-dbg-0007`
(hardened patches `0001`–`0007` with `fcxtdma = 4`), `home-ap-2g` (2.4 GHz
ch 3, 2422 MHz, 40 MHz width, `-33` to `-38 dBm`), Soundcore P40i A2DP streaming,
`bt-afh-guard` active (`0` live overlap).

#### Run 1 — Idle Wi-Fi A/B (`data/link-soak-20261207-025059`, 25 s windows)

| `btc_policy_override` | A2DP Packets (Rate) | Stalls > 50 ms | Link Events | Firmware TDMA | `dm_error_map` |
|---|---|---:|---:|---|---|
| `-1` (driver default `0006`) | 3125 (65.1 kB/s) | **0** | 0 | `type1 / rxfl0 / pol1539` (`PAUTO_TDW1B1`) | `0x0` |
| `1282` (`AUTO_TD20B1`) | 3122 (65.1 kB/s) | **0** | 0 | `type2 / rxfl0 / pol1282` | `0x0` |
| `1536` (`PAUTO_TD50B1`) | 3123 (65.1 kB/s) | **0** | 0 | `type2 / rxfl0 / pol1536` | **`0x100` (`TDMA_NONSYNC`)** |

#### Run 2 — 25 Mbit/s UDP Wi-Fi load + ping (`data/link-soak-20261207-025245`, 20 s windows)

| `btc_policy_override` | A2DP Packets (Rate) | Stalls > 50 ms | UDP Rate | Ping Loss / Avg | Link Events | Firmware TDMA |
|---|---|---:|---:|---|---:|---|
| `-1` (`PAUTO_TDW1B1`) | 2498 (65.1 kB/s, **100%**) | **0** | 3351 kB/s | 0% / 70.631 ms | 0 | `type2 / rxfl0 / pol1539` |
| `1536` (`PAUTO_TD50B1`) | 2500 (65.1 kB/s, **100%**) | **0** | 3068 kB/s | 0% / 63.066 ms | 0 | `type2 / rxfl0 / pol1536` |

- **Empirical finding (`fcxslots = 1` vs `W1` slot mutation):** Switching `W1`
  slot duration (`20 ms <-> 50 ms`) triggers `_append_slot()` in `rtw89` to send
  a slot TLV formatted for `fcxslots = 1`, which FW `0.27.129.4` refuses
  (`dm_error_map:0x100` `BTC_DCNT_TDMA_NONSYNC`) while still accepting the TDMA
  TLV. Mainline Linux `v7.3+` avoids this mismatch because it pairs
  `.fcxtdma = 4` with `.fcxslots = 2`.

### Not yet measured

- **Patch 0006 on the AP that deauthenticated the station.** The campus
  2.4 GHz BSSID was out of range after the policy result; the hotspot
  cannot show the failure. Test on a strict 2.4 GHz AP, with and without
  load, after installing the 0006 build:
  `coex-aba.sh -r -l udp -L 25 off assoc-v3 off assoc off assoc-v3 off assoc off`
  and the same without `-l udp -L 25`. A pass needs 0 link events in the
  `assoc` windows.
- **Connecting while A2DP plays.** While associating the driver uses
  `AUTO_TDW1B1` (no handshake; there is no association to signal yet).
  One patch-0005 reconnect on the campus AP failed for 40 s; the stock
  build also timed out its first authentication on every reconnect there,
  so the AP is slow to authenticate anyway. Not separated.
- **The original cafe AP.** The load runs reproduce a cliff as
  deep as it, on three APs, but not that AP itself.
- **The driver's slot table in effect.** Every measurement ran with the
  firmware's own slot defaults (driver slot TLVs refused). Upstream v7.3+
  sends them in the accepted version-2 encoding (`{dur, cxtype, cxtbl}`);
  whether that changes A2DP or Wi-Fi on this hardware is not measured.
  Patch 0007 is diagnostic only.
- **Wi-Fi capacity under PS-TDMA.** A 25 Mbit/s transmit load was carried
  (2.6-3.3 MB/s) with ping 60-101 ms; the maximum throughput and receive
  direction were not measured (large downloads were blocked on campus).
- **Other firmware.** The distro firmware 0.27.125.0 accepts the patched
  encoding too (23 Nov, `data/btc-h2c-ack-20261123-120604`: v3 14 B ret 3,
  v7/version-4 11 B ret 0 twice), so 0.27.125.0 and 0.27.129.4 need no
  version check between them. On that run Wi-Fi was on 5 GHz, where the
  commanded TDMA is off; a TDMA-on command accepted by 0.27.125.0 was not
  observed. Firmware older than 0.27.57 uses a different `ver_defs` entry
  and is untouched by patch 0005; it was not tested.
- **Window length.** Every window is 15 s; no long capture has been made
  with 0005 or 0006.

## Interpretation

See `ROOT-CAUSE.md`. Raw telemetry: `data/coex_state-121snapshots.log.gz`
(btc_info dumps, 5 s cadence), `data/guard-active-20261121-acl.txt.gz`
(23,143-line phase-1/guard-active ACL capture).
