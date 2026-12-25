# RTL8852CE Bluetooth/Wi-Fi Coexistence on Linux

[![License](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Linux-blue)
![Hardware](https://img.shields.io/badge/hardware-Realtek_RTL8852CE-red)
![Tested Kernel](https://img.shields.io/badge/tested_kernel-7.0.13-orange)
![Upstream](https://img.shields.io/badge/upstream-Linux_v7.3%2B-brightgreen)
[![ci](https://github.com/hamza-gouda1/rtl8852ce-bt-coex/actions/workflows/ci.yml/badge.svg)](https://github.com/hamza-gouda1/rtl8852ce-bt-coex/actions/workflows/ci.yml)

**Root cause, kernel patches (`0001`–`0007`), upstream RFC, reproducible A/B/A harness, and optional userspace AFH/AAC mitigation for Realtek RTL8852CE (`rtw89`) on Linux.**

## Executive Summary

On Linux kernels prior to `v7.3`, Realtek's `rtw89` driver encodes `SET_CX_POLICY` (H2C `0x10`/`0x03`) in the `v3` TLV layout for RTL8852C. The Wi-Fi firmware (`0.27.125.0` and `0.27.129.4`) **refuses every policy command with done-ack `ret 3` (`35/35` across two firmware versions)**, leaving firmware TDMA disabled (`type:0`, `rx_flow_ctrl:0`). Because RTL8852CE uses a shared antenna (`type:shared`), Bluetooth A2DP starves to **0–27%** of its Wi-Fi-off delivery rate under a `25 Mbit/s` Wi-Fi load on **both 2.4 GHz and 5 GHz**.

Patch [`0005`](patches/0005-rtw89-coex-rtl8852c-tdma-policy-encoding.patch) switches RTL8852C (`0.27.97.0+`) to the 3-byte `v7` TLV header with version `4`, which the firmware accepts (`ret 0`) and executes field for field. Enabling TDMA exposes a second driver bug: when Wi-Fi is idle, `_action_bt_a2dp()` selects `BTC_CXP_AUTO_TD20B1` without the null-frame power-save handshake (`rx_flow_ctrl:0`), causing a strict campus 2.4 GHz AP to deauthenticate the station (`reason 7`) every `8–9 s`. Patch [`0006`](patches/0006-rtw89-coex-a2dp-wl-idle-use-ps-tdma.patch) switches `BTC_WIDLE` to `BTC_CXP_PAUTO_TD50B1`.

**Mainline status:** Linux **`v7.3-rc1+`** already includes `.fcxtdma = 4` and `.fcxslots = 2` for RTL8852C firmware `0.27.97.0+` (verified by source inspection of `rtw-next`; not yet booted on this hardware), making patches `0005` and `0007` unnecessary on `7.3+`. The idle `AUTO_TD20B1` policy changed by patch `0006` remains unchanged upstream; a standalone RFC is staged in [`patches/upstream/`](patches/upstream/0001-wifi-rtw89-coex-use-PS-TDMA-for-A2DP-while-Wi-Fi-is-idle.patch) (see [`docs/UPSTREAMING.md`](docs/UPSTREAMING.md)).

## 10-Second Applicability & Kernel Matrix

Check whether your system has an RTL8852CE adapter and which kernel path applies:

```bash
lspci -nnd 10ec:c852
lsusb | grep -iE '0489:e122|realtek|bluetooth'
uname -r
sudo bash scripts/coex-diag.sh
```

| Kernel / Setup | TDMA & Slot Encoding (`0005` / `0007`) | Idle A2DP Policy (`0006`) | Recommended Action |
|---|---|---|---|
| **Linux `< 7.3`** (`6.x`–`7.2`) | Missing — stock `v3` TLV refused (`ret 3`) | `AUTO_TD20B1` (no null-frame PS) | Build out-of-tree `patches/0001`–`0006` (or `dkms/`) + `swap-modules.sh` |
| **Linux `>= 7.3`** | Included upstream for `WL_FW 0.27.97.0+` | Still `AUTO_TD20B1` upstream | Test stock `7.3+`; apply [`patches/upstream/0001-*.patch`](patches/upstream/0001-wifi-rtw89-coex-use-PS-TDMA-for-A2DP-while-Wi-Fi-is-idle.patch) if idle deauths occur |
| **No kernel rebuild possible** | Cannot alter `SET_CX_POLICY` | Unchanged | Optional userspace [`bt-afh-guard` + AAC](docs/SOLUTION.md) lowers 2.4 GHz collision airtime only |

[`scripts/coex-diag.sh`](scripts/coex-diag.sh) inspects kernel version, Secure Boot state, PCI/USB IDs, loaded `rtw89` module paths, WL firmware version, safe `btc_info` state (refusing stale pre-`0004` debugfs trees), and PII-scrubs its output automatically.

## Failure & Fix Sequence

```mermaid
sequenceDiagram
    participant DRV as rtw89 Driver
    participant FW as RTL8852CE WL Firmware
    participant AP as Wi-Fi Access Point

    rect rgb(60, 22, 22)
        Note over DRV,AP: Stock Driver (&lt; Linux 7.3)
        DRV->>FW: SET_CX_POLICY (v3 TLV, 14 B)
        FW-->>DRV: H2C done-ack ret 3 (refused 35/35)
        Note over FW: TDMA stays type:0 -> 0-27% A2DP under 25 Mbit/s load
    end

    rect rgb(60, 48, 18)
        Note over DRV,AP: Patch 0005 alone (WL idle)
        DRV->>FW: SET_CX_POLICY (v7 hdr + ver 4, 11 B)
        FW-->>DRV: H2C done-ack ret 0 (accepted)
        Note over FW: AUTO_TD20B1 (rx_flow_ctrl:0, no null-frame PS)
        AP->>DRV: Unacknowledged frames during BT slot -> Deauth reason 7 (8-9 s)
    end

    rect rgb(20, 54, 30)
        Note over DRV,AP: Patch 0005 + 0006 (or Linux v7.3+ + 0006 RFC)
        DRV->>FW: PAUTO_TD50B1 (idle) / PAUTO_TDW1B1 (busy)
        FW->>AP: Null-frame power-save handshake (buffers downlink)
        Note over DRV,AP: 98-100% A2DP delivery under 25 Mbit/s load, 0 link events
    end
```

## Measured Results (`25 Mbit/s` Wi-Fi Load & Live Verification)

All windows below used `scripts/coex-aba.sh` (`15 s` windows, `25 Mbit/s` UDP TX flood to the gateway) and `scripts/link-soak.sh` (`20–25 s` steady-link windows) on one ASUS TUF Gaming F16 (`RTL8852CE`, WL FW `0.27.129.4`, `bt-afh-guard` active with `0` overlap):

| Condition / Build | Band & AP | A2DP Delivery (`kB/s`) | vs Wi-Fi Off (`65.1 kB/s`) | Stalls `> 50 ms` | Link Events | Source |
|---|---|---:|---:|---:|---:|---|
| Stock `v3` encoding (`ret 3`) | 2.4 GHz campus (4 windows) | `5.1–10.4` | **8–16%** | `9.3–10.4 s` starved | `0` | [`MEASUREMENTS.md`](docs/MEASUREMENTS.md#under-wi-fi-load-campus-ap-and-hotspot-22-nov-afternoon) |
| Stock `v3` encoding (`ret 3`) | 5 GHz campus (4 windows) | `0.0–4.8` | **0–7%** | `0 pkts` (3/4 windows) | `0` | [`MEASUREMENTS.md`](docs/MEASUREMENTS.md#under-wi-fi-load-campus-ap-and-hotspot-22-nov-afternoon) |
| Stock `v3` encoding (`ret 3`) | 2.4 GHz hotspot (1 window) | `17.4` | **27%** | `37` (`9.0 s` starved) | `0` | [`MEASUREMENTS.md`](docs/MEASUREMENTS.md#under-wi-fi-load-campus-ap-and-hotspot-22-nov-afternoon) |
| Patch `0005` / `0006` build | 5 GHz campus (4 windows) | `65.1` | **100%** | **`0`** | `0` | [`MEASUREMENTS.md`](docs/MEASUREMENTS.md#under-wi-fi-load-campus-ap-and-hotspot-22-nov-afternoon) |
| Patch `0005` + `PAUTO_TD20B1`/`TD50B1`/`TDW1B1` | 2.4 GHz hotspot (5 windows) | `63.9–65.1` | **98–100%** | `0–2` (`0` for `TD50B1`/`TDW1B1`) | `0` | [`MEASUREMENTS.md`](docs/MEASUREMENTS.md#under-wi-fi-load-campus-ap-and-hotspot-22-nov-afternoon) |
| Patch `0006`/`0007` build (`-1` auto & `1536`) | 2.4 GHz home AP ch 3 / 40 MHz (2026-12-07) | `65.1` | **100%** | **`0`** | `0` | [`link-soak-20261207-025245`](data/link-soak-20261207-025245/NOTE.txt) |

**Experimental bounds (verified explicitly):**
- Patch `0006` (`PAUTO_TD50B1`) selects the PS-TDMA idle policy on hardware (`btc_info` firmware readback `1536`), but has **not yet been re-tested on the exact 2026-11-22 campus ch-6 AP** that triggered `AUTO_TD20B1` reason-7 deauthentication.
- Earlier September `BT_FW_coex:0` / empty `afh_map` observations were a pre-`0003` driver report-parsing artifact (`MREG` length mismatch); the September 5-phase policy A/B (`1.68` / `3.18` / `1.28`) is retracted (see [`docs/ROOT-CAUSE.md`](docs/ROOT-CAUSE.md#earlier-observations-superseded)).

## Safe Kernel Patch Install & Rollback

### 1. Build Out-of-Tree Modules (Pre-7.3 Kernels)

Extract `drivers/net/wireless/realtek/rtw89` from your running kernel's source tree, apply `0001`–`0006` (or `0001`–`0007` for slot-TLV diagnostics), and build:

```bash
KVER=$(uname -r | cut -d- -f1)
tar -xf "linux-${KVER}.tar.xz" "linux-${KVER}/drivers/net/wireless/realtek/rtw89"
cd "linux-${KVER}"
for p in /path/to/rtl8852ce-bt-coex/patches/000[1-6]-*.patch; do
  git apply "$p" || patch -p1 < "$p"
done

cd drivers/net/wireless/realtek/rtw89
cp /path/to/rtl8852ce-bt-coex/patches/Makefile .
make -j"$(nproc)"
```

For persistent DKMS builds across point updates within your prepared `< 7.3` kernel series, see [`dkms/README.md`](dkms/README.md) (including UEFI Secure Boot MOK signing, fallback-kernel `dpkg` recovery, and `>= 7.3` removal).

### 2. Swap Modules with Automatic Rollback

```bash
sudo bash scripts/swap-modules.sh /path/to/linux-"${KVER}"/drivers/net/wireless/realtek/rtw89 /var/tmp/rtw89-work
```

[`scripts/swap-modules.sh`](scripts/swap-modules.sh) moves stock `.ko`/`.ko.zst`/`.ko.xz` modules into `orig-backup/` (never deletes), checks Secure Boot module signatures upfront, refuses `<->` `>= 7.3` kernels without `--force`, unloads all four `rtw89` modules safely, verifies all four `modinfo -n` paths, and rolls back automatically on any failure. Restore stock modules anytime with:

```bash
sudo bash scripts/swap-modules.sh --restore /var/tmp/rtw89-work
```

### 3. Verify Active Fix

```bash
sudo bash scripts/coex-diag.sh
```

Confirm `fcxtdma[4/4]` (previously `[4/3]`) and `[tdma_policy]` transitions in `btc_info`.

## Optional Userspace Layer (`bt-afh-guard` + PipeWire AAC)

If you cannot patch `< 7.3` kernels (or want additional 2.4 GHz channel-avoidance / lower Bluetooth airtime alongside the driver fix), [`docs/SOLUTION.md`](docs/SOLUTION.md) documents the optional userspace layer:

- **`scripts/bt-afh-guard`**: systemd service programming `HCI_Set_AFH_Host_Channel_Classification` (`0x03`/`0x003F`) from the live Wi-Fi center frequency and width with Command Complete verification (`scripts/hci-cmd.py`), per-link live map readback (`--status`), and a `30 s` hold-down.
- **`scripts/build-aac-plugin.sh`**: builds PipeWire's `libspa-codec-bluez5-aac.so` from the exact installed PipeWire release.

```bash
bash scripts/build-aac-plugin.sh       # optional: AAC codec plugin
sudo bash scripts/install.sh           # installs bt-afh-guard (+ AAC if built)
sudo bash scripts/uninstall.sh         # clean removal + resets host AFH map
```

<p align="center">
  <img src="docs/img/afh-channel-map.svg" alt="Host AFH classification mask avoiding a 40 MHz Wi-Fi channel while preserving >= 20 usable Bluetooth channels." width="760">
</p>

## Repository Layout

| Path | Contents |
|---|---|
| [`patches/`](patches/) | Linux `7.0.13` `rtw89` patch series (`0001`–`0007`), parameterized `Makefile`, and standalone upstream RFC in [`patches/upstream/`](patches/upstream/) |
| [`dkms/`](dkms/) | [`dkms.conf`](dkms/dkms.conf) and [`dkms/README.md`](dkms/README.md) for pre-`7.3` DKMS builds pinned to the prepared kernel series, Secure Boot MOK signing, and `v7.3+` EOL removal |
| [`scripts/`](scripts/) | [`coex-diag.sh`](scripts/coex-diag.sh), [`swap-modules.sh`](scripts/swap-modules.sh), [`coex-aba.sh`](scripts/coex-aba.sh), [`link-soak.sh`](scripts/link-soak.sh), [`btc-h2c-ack-probe.sh`](scripts/btc-h2c-ack-probe.sh), [`btc-slot-probe.sh`](scripts/btc-slot-probe.sh), [`btc-slot-ab.sh`](scripts/btc-slot-ab.sh), [`wifi-fw-override.sh`](scripts/wifi-fw-override.sh), [`hci-acl-capture.py`](scripts/hci-acl-capture.py), [`hci-cmd.py`](scripts/hci-cmd.py), [`sanitize-telemetry.py`](scripts/sanitize-telemetry.py), `bt-afh-guard`, and PipeWire/BlueZ helpers |
| [`docs/`](docs/) | [`ROOT-CAUSE.md`](docs/ROOT-CAUSE.md) · [`UPSTREAMING.md`](docs/UPSTREAMING.md) · [`MEASUREMENTS.md`](docs/MEASUREMENTS.md) · [`SOLUTION.md`](docs/SOLUTION.md) · [`USAGE.md`](docs/USAGE.md) |
| [`tests/`](tests/) | Dependency-free bash + Python `unittest` suite ([`tests/run.sh`](tests/run.sh)) |
| [`data/`](data/) | Sanitized raw telemetry, H2C ack sweeps, A/B/A captures, and steady-link soaks ([`data/README.txt`](data/README.txt)) |

## Contributing, Citation & Licensing

- **Hardware telemetry:** Run `sudo bash scripts/coex-diag.sh -o diag.txt` (output is sanitized automatically) and open a [Hardware Report](.github/ISSUE_TEMPLATE/hardware_report.yml). See [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **Citation:** See [`CITATION.cff`](CITATION.cff) (rendered by GitHub's *Cite this repository* button).
- **Author:** Hamza Gouda (`hraafat357@gmail.com`).
- **Licensing:** Scripts, systemd unit, docs, and data are `GPL-2.0-only` ([`LICENSE`](LICENSE)); kernel patches and DKMS config are dual-licensed `GPL-2.0-only OR BSD-3-Clause` matching upstream `rtw89` ([`LICENSES/README.md`](LICENSES/README.md)). **No proprietary firmware blobs are distributed in this repository.**
