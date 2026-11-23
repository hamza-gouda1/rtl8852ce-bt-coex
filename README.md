# RTL8852CE Coexistence Investigation and Single-Laptop Workaround

![License](https://img.shields.io/badge/license-GPL--2.0-blue)
![Platform](https://img.shields.io/badge/platform-Linux-blue)
![Kernel](https://img.shields.io/badge/tested_kernel-7.0.13-orange)
![Hardware](https://img.shields.io/badge/hardware-Realtek_RTL8852CE-red)
![Status](https://img.shields.io/badge/status-validated_on_one_laptop-orange)
[![ci](https://github.com/hamza-gouda1/rtl8852ce-bt-coex/actions/workflows/ci.yml/badge.svg)](https://github.com/hamza-gouda1/rtl8852ce-bt-coex/actions/workflows/ci.yml)

**Bluetooth audio stuttering while 2.4 GHz Wi-Fi is busy on an RTL8852CE laptop?**
This repository documents a strongly indicated firmware coexistence problem,
measurements from one ASUS laptop, and an AFH/AAC workaround validated on that laptop.

**Root cause found (2026-11-22):** the Wi-Fi firmware refuses every
coexistence policy command the stock `rtw89` sends for RTL8852C (done-ack
return code 3, 35 of 35 on two firmware versions), so time-division (TDMA)
never runs and Bluetooth gets no protected air time. Patch 0005 sends the one
encoding the firmware accepts, and the firmware then runs the commanded
TDMA. With TDMA running, the driver's policy for A2DP while Wi-Fi is idle
(no power-save handshake) got the laptop dropped by a campus AP every 8-9 s;
patch 0006 uses the power-save variant. Under a 25 Mbit/s Wi-Fi load, where
the stock driver delivered 0-27% of the Wi-Fi-off A2DP rate on three APs
(2.4 **and** 5 GHz), patch 0005 delivered 100% on 5 GHz and the power-save
policies 98-100% on 2.4 GHz, with the link up. The 0006 build selects the
power-save idle policy; on the AP that dropped the laptop it is **not yet
verified**. **Upstream:** mainline Linux **v7.3+** already sends the TDMA and
slot-table encodings this firmware accepts (RTL8852C entry for firmware
0.27.97+), so on a 7.3+ kernel patches 0005/0007 should be unnecessary
(read from the source, not yet run here); the idle policy that 0006 changes
is unchanged upstream. See [ROOT-CAUSE.md](docs/ROOT-CAUSE.md) and
[the measurements](docs/MEASUREMENTS.md#why-time-division-never-ran-2026-11-22).
The earlier "BT coex version 0" and empty-AFH-report findings were a driver
report-parsing artifact (fixed by patch 0003).

The AFH/AAC workaround produced clean audio in the recorded single-laptop
validation with Wi-Fi as the only network link.

The later controlled SBC rerun could not isolate the workaround's effect.
Both host classifications resulted in live Bluetooth maps with zero measured
Wi-Fi overlap. Validation currently covers one laptop. A later guard-active capture on
the same laptop still recorded stalls with zero measured overlap. Read the [measurements and experimental
limits](docs/MEASUREMENTS.md#controlled-sbc-rerun-2026-11-08) alongside the
[workaround instructions](docs/SOLUTION.md).

<p align="center">
  <img src="docs/img/afh-channel-map.svg" alt="Example host AFH classifications with all 79 channels allowed and a restricted mask. The controller combines these hints with its own assessment." width="760">
</p>

---

## Try the validated workaround

No kernel build, no driver swap, no reboot. It works with the stock `rtw89` driver.

```bash
git clone https://github.com/hamza-gouda1/rtl8852ce-bt-coex.git
cd rtl8852ce-bt-coex

# Optional but recommended: AAC codec for PipeWire (Debian/Ubuntu ship without it)
sudo apt install build-essential meson ninja-build pkg-config libfdk-aac-dev \
     libdbus-1-dev libsbc-dev libbluetooth-dev libglib2.0-dev libudev-dev
bash scripts/build-aac-plugin.sh

# Install the AFH guard service (+ the AAC plugin if you built it)
sudo bash scripts/install.sh
```

Then put the earbuds in their case, run `sudo systemctl restart bluetooth`,
and take them out again. Check it's working with
`journalctl -t bt-afh-guard`, or run `sudo bash scripts/bt-afh-guard --status`
for the Wi-Fi block, host mask and the live hop map of every connected link.
Remove everything with `sudo bash scripts/uninstall.sh`.

---

## Is your laptop affected?

You have an **RTL8852CE** combo card (also check RTL8852B / 8851B — same
family) and:

- Bluetooth audio (A2DP) stutters or skips **only while 2.4 GHz Wi-Fi is busy**
- Moving the router or phone closer/farther doesn't fully fix it
- Every power-save tweak and driver reinstall changed nothing
- Windows on the same hardware played the same audio clean

Read `sudo cat /sys/kernel/debug/rtw89/btc_info` once the instrumented
driver is loaded. On the reference laptop the telling lines are
`fcxtdma[4/3]` and a `[tdma_policy]` stuck at `type:0`. `BT_FW_coex:0` and an
empty `afh_map` without patch 0003 are a parsing artifact, not a firmware
fact. With the patch-0003 build, `sudo bash scripts/btc-h2c-ack-probe.sh 0:-1:N`
shows whether your firmware refuses the policy command (`ret3`). See
[Contributing](CONTRIBUTING.md) for details on sharing a capture.

## Results at a glance

| Metric (600 s A2DP playback, 37,149 packets) | Value |
|---|---:|
| Audio delivery stalls > 50 ms | **488** |
| Accumulated silence | **74 s (12.3% of wall time)** |
| Worst single gap | 541 ms |
| Wi-Fi→BT AFH map during entire capture | empty (parser artifact, see ROOT-CAUSE.md) |
| Coexistence mailbox messages rejected | **~50%** (41,154 NACKs) |
| HCI-level anomalies (disconnects, errors) | 0 |

The initial policy comparison used five 50-second phases.

| Coex scheme (50 s each) | stalls/s | starved | worst gap |
|---|---:|---:|---:|
| Default (auto) | 1.68 | 7.0 s | 283 ms |
| BT-exclusive policy (`OFF_BT`) | **3.18** ✗ | 15.6 s | 366 ms |
| PS-TDMA variant | **1.28** ✓ | 4.3 s | 128 ms |

This comparison is no longer counted as evidence: the installed module turned
out to lack the policy-override parameter the test wrote to, and the firmware
refuses every policy command anyway (see [ROOT-CAUSE.md](docs/ROOT-CAUSE.md)).
Full data and the controlled rerun are in [MEASUREMENTS.md](docs/MEASUREMENTS.md).

## Failure chain

```mermaid
flowchart TD
    A["rtw89 encodes the 8852C TDMA policy as v3"] --> B["WL firmware refuses SET_CX_POLICY (ret 3), measured"]
    B --> C["TDMA never runs: report type 0, 0 null frames, measured"]
    C -.-> D["No protected BT air time on the shared antenna"]
    D -.-> E["A2DP starvation while associated, measured; causal link to C not yet tested"]
```

The measurements cover one laptop. Independent reports are needed to determine
which other hardware and firmware combinations exhibit the same behavior.

## Known issues (reference laptop, 2026-11-20 boot)

- **Patch 0001 without 0004 is unsafe across module reloads.** Its
  root-level `/sys/kernel/debug/rtw89` dir is never removed, so after a
  reload the new driver cannot create its own (`failed to create debugfs dir
  (-17)`) and every read of the stale `btc_info` oopses the kernel (28 oopses
  on 2026-11-21). Apply 0004; if it already happened, do not read the dir and
  reboot.
- **`swap-modules.sh` before 2026-11-22 never installed a rebuilt module**
  when an out-of-tree build was already installed; it only reloaded. Measured
  consequence: the 0002 policy knobs were not in the installed module.
- **Distro firmware updates can replace an upstream Wi-Fi blob.** The
  0.27.129.4 blob installed in `/lib/firmware/rtw89/` on 2026-09-17 was back
  to the distro's 0.27.125.0 by 2026-11-21; `scripts/wifi-fw-override.sh`
  uses `/lib/firmware/updates/` instead.

- **Weak-signal beacon loss.** At −83 dBm / MCS 3 the link logged 144
  `CTRL-EVENT-BEACON-LOSS` and 10 disconnects (reason=4,
  `locally_generated=1`) in one boot, with `rtw89 ... timed out to flush
  queues` spikes. The largest burst (78 events in one hour) overlapped A2DP
  streaming — a single observation, not a correlation; the new
  [Wi-Fi health tooling](#whats-in-the-box) exists to measure it properly.
- **Bluetooth → Wi-Fi direction — measured.** On a channel-4 AP the opposite
  cliff was demonstrated: with the AFH map verified at zero overlap, Wi-Fi
  association alone throttled Bluetooth audio delivery 3× and starved it up
  to 63% of wall time, reversing within seconds when Wi-Fi is turned off
  (A/B/A controlled; see [MEASUREMENTS.md](docs/MEASUREMENTS.md)). Whether
  streaming audio in turn degrades Wi-Fi is still being measured with
  `scripts/wifi-health-capture.sh` + `scripts/analyze-wifi-health.py`.
- **`[RX_DCK] S1 RXDCK timeout`** in the kernel log on boots where Bluetooth
  audio streams — the shared antenna disturbing the Wi-Fi RF calibration
  (see [SOLUTION.md §7](docs/SOLUTION.md#7-other-things-found-on-the-reference-laptop)).
- **Version drift.** The installed `/usr/local/sbin/bt-afh-guard` can lag the
  repo copy; `install.sh` now prints installed vs repo version before
  replacing, and the daemon reports itself via `--version`.

## What's in the box

| Path | Contents |
|---|---|
| `patches/` | Patches for the vanilla `rtw89` driver (7.0.13), applied in order: **0001** enables the coexistence debugfs telemetry on kernels without `CONFIG_CFG80211_DEBUGFS` (liquorix et al.); **0002** adds coex-policy tuning knobs (`btc_policy_override`, `btc_w1_dur_ms`); **0003** keeps parsing firmware reports after a length-mismatched one (fixes the "BT coex v0" artifact) and adds TDMA diagnostic knobs (`btc_rpt_wl_all`, `btc_tdma_fmt`, `btc_tdma_fver`, `btc_policy_no_slot`); **0004** removes the debugfs dir on unload (without it, any reload leaves a dir whose reads oops the kernel); **0005** sends the RTL8852C TDMA policy in the encoding the firmware accepts; **0006** uses PS-TDMA (`PAUTO_TD50B1`) for A2DP while Wi-Fi is idle, so the AP is told when the station is away; **0007** (diagnostic, defaults unchanged) re-encodes the slot-table TLV (`btc_slot_fmt`, `btc_slot_fver`, `btc_slot_order7`) |
| `scripts/coex-aba.sh` · `scripts/btc-h2c-ack-probe.sh` · `scripts/wifi-fw-override.sh` | A/B/A harness for the association cliff (ACL metric + btc_info + firmware done-acks per window; `-l down\|udp` loads Wi-Fi during associated windows); the firmware's accept/refuse codes for the coex policy command per TDMA encoding; run an upstream `rtw8852c_fw-2.bin` from `/lib/firmware/updates/` without touching the distro package |
| `scripts/bt-afh-guard` + `scripts/hci-cmd.py` + `systemd/` | **The workaround (v1.1).** A hardened daemon that keeps the BT controller's AFH map in sync with the live Wi-Fi channel and width: every send is verified against the controller's Command Complete status, the live hop map is read back per link (`--status`), and a 30 s hold-down rides out Wi-Fi flaps. `hci-cmd.py` is a dependency-free verified HCI sender; `install.sh` warns on version drift |
| `tests/` | Dependency-free test suite for the mask logic, the verified sender (replaying recorded controller output) and the hold-down state machine, run in CI |
| `scripts/wifi-health-capture.sh` + `scripts/analyze-wifi-health.py` | Measure the Bluetooth → Wi-Fi direction: sample link health + A2DP state every 2 s, compare beacon loss / retries / disconnects while audio runs vs suspended |
| `scripts/afh-positive-control.sh` | Positive control for the causal claim: forces Wi-Fi overlap with the (invalid-as-workaround) confined mask to test whether overlap actually produces stalls |
| `scripts/` | The rest of the toolkit: verified module swap with auto-rollback, 10-minute correlated capture harness (HCI + traffic + coex state), policy A/B tester, direct-AFH A/B experiment, and a Bluetooth speaker repair kit |
| `scripts/build-aac-plugin.sh` | Builds PipeWire's AAC Bluetooth codec for your exact installed PipeWire version |
| `scripts/install.sh` / `uninstall.sh` | One-command install and removal of the workaround |
| `docs/` | [`SOLUTION.md`](docs/SOLUTION.md) · [`ROOT-CAUSE.md`](docs/ROOT-CAUSE.md) · [`MEASUREMENTS.md`](docs/MEASUREMENTS.md) · [`USAGE.md`](docs/USAGE.md) |
| `data/` | Raw telemetry: 121 coex-state snapshots, traffic log, stall tables |

**Reproducibility:** applying the patches in order to pristine 7.0.13
sources produces `coex.c` and `debug.c` byte-identical to the builds used for
the measurements. The builds also carry two identity markers outside the
patches (an `OUT-OF-TREE BUILD` log line and `MODULE_VERSION("otree-dbg…")`
in `core.c` / `rtw8852ce.c`).

## Quick start

<details open>
<summary><b>1 — Build the instrumented driver</b> (out-of-tree, no reboot)</summary>

```bash
# Match your running kernel's source version
KVER=$(uname -r | cut -d- -f1)          # e.g. 7.0.13
wget "https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-${KVER}.tar.xz"
tar -xf "linux-${KVER}.tar.xz"
cd "linux-${KVER}"

# Apply the patches in order — from the KERNEL ROOT
# (0001-0002 alone give the telemetry; the fix needs 0001-0006)
for p in /path/to/rtl8852ce-bt-coex/patches/000[1-6]-*.patch; do patch -p1 < "$p"; done

# Build out-of-tree with debugfs + debug enabled
cd drivers/net/wireless/realtek/rtw89
cp /path/to/rtl8852ce-bt-coex/patches/Makefile .
make -C /lib/modules/"$(uname -r)"/build M="$PWD" modules
```

</details>

<details>
<summary><b>2 — Swap it in</b> (10 s Wi-Fi blip, auto-rollback, Bluetooth untouched)</summary>

```bash
sudo bash scripts/swap-modules.sh
```

The script moves the stock modules aside (never deletes), explicitly unloads
**all four** rtw89 modules (a plain `modprobe -r` silently leaves the stock
core loaded — see [`docs/USAGE.md`](docs/USAGE.md)), verifies each loaded
module's identity via sysfs, and rolls everything back automatically if any
step fails — even if your session dies mid-swap.

</details>

<details>
<summary><b>3 — Read the card's mind</b></summary>

```bash
sudo cat /sys/kernel/debug/rtw89/btc_info
```

Coex protocol versions, BT link state, TDMA slot tables, AFH map, mailbox
statistics — everything this investigation was built on.

</details>

<details>
<summary><b>4 — Reproduce the experiments</b></summary>

```bash
sudo bash scripts/btc-policy-test.sh   # 5-policy A/B, per-phase stall counts
sudo bash scripts/afh-test2.sh         # direct-AFH mask A/B (music playing!)
```
`afh-test2.sh` computes the BT channel mask from your **live** Wi-Fi
frequency, programs it with the standard HCI command
`Set AFH Host Channel Classification` (OGF 0x03 / OCF 0x003F), verifies the
stream is up, and captures 45 s masked vs 45 s unmasked.

</details>

## The AFH workaround in one picture

The Wi-Fi firmware is supposed to hand the BT side a "avoid these channels"
map through the vendor mailbox — a path that is dead on Linux. But AFH
classification is also a **standard Bluetooth HCI command**, so the host can
deliver the same message itself:

```
Wi-Fi ch 11, 20 MHz (2452–2472 MHz)  →  avoid BT channels ~48–72
Wi-Fi ch 11, 40 MHz (2432–2472 MHz)  →  avoid BT channels ~28–72

hcitool cmd 0x03 0x003F <10-byte mask>    # bit n = BT channel n: 1 = usable, 0 = avoid
```

`scripts/bt-afh-guard` does this automatically and keeps doing it: it reads
the live center frequency **and width**, re-sends after controller resets and
channel changes, and runs as a systemd service.

**Status — validated on one laptop.** With Wi-Fi as the only link and two
parallel downloads, A2DP played cleanly. A recorded live map used channels
0–23 and 77–78. In the later controlled SBC rerun, both classifications
already excluded Wi-Fi overlap, so that rerun could not isolate the guard's effect.

> v0.1's `afh-test2.sh` had the mask polarity inverted. It confined Bluetooth
> *to* the Wi-Fi block instead of away from it. That is corrected in v1.0;
> details in [`docs/SOLUTION.md`](docs/SOLUTION.md#2-the-bug-that-hid-the-fix-in-v01).

## FAQ

<details>
<summary><b>Will this fix my stutter?</b></summary>
The workaround was validated on one reference laptop. With <code>bt-afh-guard</code> running, A2DP
audio stayed clean while 2.4 GHz Wi-Fi was the only network link and was
saturated by downloads. AAC (optional) lowers Bluetooth airtime further. If
your Wi-Fi signal is very weak, also set the router's 2.4 GHz width to 20 MHz
(see <a href="docs/SOLUTION.md">SOLUTION.md §6</a>). The capture harness still
helps investigate <i>your</i> setup. The controlled SBC rerun could not isolate the guard's effect.
</details>

<details>
<summary><b>My laptop doesn't have the RTL8852CE. Anything here for me?</b></summary>
The methodology (debugfs coex telemetry, HCI-level AFH programming, stall
measurement from <code>btmon</code>) transfers to any Realtek combo card of
the 8852/8922 families and to any "BT dies when Wi-Fi works" investigation.
The patches are 8852C-specific.
</details>

<details>
<summary><b>Why does Windows not have this problem?</b></summary>
Not established. The Bluetooth and Wi-Fi firmware agree on the coexistence
protocol on Linux too (v7 / v7 once patch 0003 parses the report). What fails
on Linux is the driver's TDMA policy command, which the Wi-Fi firmware
refuses; the Windows driver presumably sends the encoding the firmware
accepts, but that has not been observed.
</details>

<details>
<summary><b>Firmware blobs?</b></summary>
Never distributed here. Patches and tools only; firmware comes from your
distro's <code>linux-firmware</code> package (BT side:
<code>rtl_bt/rtl8852cu_fw_v2</code>, verified identical to upstream HEAD).
</details>

<details>
<summary><b>Which kernels/hardware?</b></summary>
Developed on Ubuntu 24.04 + liquorix 7.0.13, ASUS TUF Gaming F16 (FX608JHR,
Foxconn RTL8852CE, BT USB ID 0489:e122). Patches are source-level and should
apply to nearby kernel versions; the coex findings apply to the whole
RTL8852C family.
</details>

## Roadmap

- [x] Instrumented driver pipeline (patch → build → verified module swap)
- [x] Correlated capture harness (HCI ∥ traffic ∥ coex state)
- [x] Root-cause characterization (121-sample telemetry)
- [x] Coex policy A/B (5 schemes, objective stall counts)
- [x] Direct-AFH HCI workaround demonstrated
- [x] Mask polarity bug found and fixed (v1.0)
- [x] **Stress-load validation** of the AFH mask (Wi-Fi-only, saturated)
- [x] **Persistent AFH programming** on channel change / reconnect (`bt-afh-guard`)
- [x] AAC codec build for PipeWire (less airtime, better sound)
- [x] **Verified sends** (Command Complete status parsed), **live-map readback** (`--status`), tests + CI for the mask logic (v1.1)
- [x] **Hold-down** so Wi-Fi flaps no longer drop the mask (v1.1)
- [x] **Bluetooth → Wi-Fi health tooling** and an **AFH positive control** to test the causal claim (v1.1)
- [x] **10-minute capture with the guard active** (2026-11-21): 1,099 stalls > 50 ms / 204.9 s starvation **with verified zero-overlap live maps** — overlap was not the bottleneck that night; the 488 comparison is confounded and no guard-vs-no-guard conclusion can be drawn (see [MEASUREMENTS.md](docs/MEASUREMENTS.md))
- [x] **Root cause of the missing time-division** (2026-11-22): the WL firmware refuses every stock `SET_CX_POLICY` (ret 3, 35/35 on fw 0.27.125.0 and 0.27.129.4); patch 0005's encoding is accepted and the firmware runs the commanded PS-TDMA
- [x] **Patch 0005 against a mild cliff** (phone hotspot, 2026-11-22): delivery 68%/90% stock → 100%/100% with 0005; ping 9-10 ms → 31-72 ms
- [x] **The severe cliff under load** (2026-11-22, `coex-aba.sh -l udp -L 25`): stock 0-27% on three APs including 5 GHz; patch 0005 100% on 5 GHz; PS-TDMA 98-100% on 2.4 GHz with the link up
- [x] **Idle-policy link loss found** (2026-11-22): with 0005, `AUTO_TD20B1` (no power-save handshake) got the laptop deauthenticated every 8-9 s on a campus AP; patch 0006 switches to `PAUTO_TD50B1`
- [ ] **Verify the 0006 build on a strict 2.4 GHz AP**, with and without load: `coex-aba.sh -r [-l udp -L 25] off assoc-v3 off assoc off assoc-v3 off assoc off`, needing 0 link events in the `assoc` windows
- [x] **Slot-table encoding found** (2026-11-23, diagnostic patch 0007): only a 3-byte-header TLV with version 2 is accepted; `SET_SLOT_TABLE` is refused too, so the firmware runs its own slot defaults
- [ ] Slot-table field order for version 2 (not determined; no slot change proposed); Wi-Fi capacity (not just a fixed load) under PS-TDMA
- [ ] Run the 3-condition Wi-Fi health protocol and the AFH positive control on hardware
- [x] **Upstream checked** (2026-11-23, source reading): mainline v7.3+ already has an RTL8852C entry for firmware 0.27.97+ with the TDMA encoding of patch 0005 and the version-2 slot encoding, so 0005/0007 are not needed upstream; not yet run on a v7.3 kernel here
- [ ] Send the drafted RFC for patch 0006 (the idle policy is unchanged upstream) after the strict-AP test; run a v7.3+ kernel on this hardware

## Contributing

Issue reports with a `btc_info` dump (after building patch 0001) are gold —
they map the handshake gap across hardware variants. See
[`CONTRIBUTING.md`](CONTRIBUTING.md).

## Crediting this work

If this repository helps your research, debugging, or a patch of your own,
a link back or a citation (see [`CITATION.cff`](CITATION.cff), rendered by
GitHub's "Cite this repository" button) is appreciated.

## Author

**Hamza Gouda** — investigation, hardware experiments, measurements, and
tooling. Every number in these docs is reproducible from the scripts and raw
telemetry in [`data/`](data/).

If this repository diagnosed or fixed your laptop, please **star it** and
share your `btc_info` dump and test conditions so compatibility can be checked
on additional laptops.

Scripts and docs are GPL-2.0-only; the kernel patches are GPL-2.0-only OR
BSD-3-Clause, matching the upstream driver. See [`LICENSES/`](LICENSES/README.md).
**No firmware blobs are or will ever be distributed here.**
