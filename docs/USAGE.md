# Usage Guide

All scripts back up originals and/or are runtime-only unless noted.
Each script header documents its options and safety invariants.

## Diagnostic & Verification Layer

- **`coex-diag.sh`** — `sudo bash scripts/coex-diag.sh [-o OUTFILE] [--no-scrub]`.
  Safe, read-only collector reporting kernel `< 7.3` vs `>= 7.3` applicability,
  Secure Boot state, PCI `10ec:c852` / USB BT IDs, loaded `rtw89` module
  paths/versions/parameters, WL firmware version, safe `btc_info` readback
  (refusing stale pre-`0004` root debugfs dirs), `bt-afh-guard` status, and
  PipeWire AAC presence. Output is scrubbed by `sanitize-telemetry.py` unless
  `--no-scrub` is passed.
- **`sanitize-telemetry.py`** — `python3 scripts/sanitize-telemetry.py --in-place <path>`.
  Deterministically scrubs MAC/BSSID addresses, hostnames, SSIDs, and
  RFC1918/campus IPv4 addresses across `.txt`, `.log`, `.csv`, and `.gz` files
  while keeping firmware versions, hex masks, and numeric metrics intact.

## Kernel Driver & Firmware Layer

- **`swap-modules.sh`** — install/reload out-of-tree `rtw89` modules or restore
  stock distro modules cleanly:
  - `sudo bash scripts/swap-modules.sh [SRC_DIR [WORK_DIR]]`
  - `sudo bash scripts/swap-modules.sh --restore [WORK_DIR]`
  Detects `.ko.zst`/`.ko.xz`/`.ko` stock modules, moves originals to
  `orig-backup/` (never deletes), refuses `<->` `>= 7.3` kernels without
  `--force`, checks Secure Boot module signatures upfront, unloads all four
  `rtw89` modules safely (ignoring `SIGHUP`), verifies all four `modinfo -n`
  entries, checks initramfs shadowing, and rolls back automatically on failure.
  On UEFI Secure Boot systems, enroll a MOK key (or use DKMS — see
  [`dkms/README.md`](../dkms/README.md)) before loading out-of-tree modules.
- **`wifi-fw-override.sh`** — `sudo bash scripts/wifi-fw-override.sh install <rtw8852c_fw-2.bin>`
  (or `remove` / `show <image>`). Places a user-supplied `rtw8852c_fw-2.bin`
  into `/lib/firmware/updates/rtw89/` without modifying distro packages.

## Firmware Coexistence & Measurement Harnesses

- **`coex-aba.sh`** — `sudo bash scripts/coex-aba.sh [-r] [-P] [-N] [-l down|udp] [-L MBPS] [-d SECONDS] [-s SETTLE] [-i IFACE] COND...`.
  Controlled A/B/A harness measuring A2DP ACL delivery (`kB/s`, `pkts/s`,
  stalls `> 50 ms`), `btc_info` before/after, `SET_CX_POLICY` done-ack codes
  (`-r`), Wi-Fi load (`-l udp -L 25`), and kernel link events. Use `-P`
  (`--no-ping`) when testing true `BTC_WIDLE` so periodic ping does not push
  `rtw89` into `PAUTO_TDW1B1`. Automatically scrubs outputs (`-N` disables).
- **`link-soak.sh`** — `sudo bash scripts/link-soak.sh [-P] [-r] [-N] [-l MBPS] [-i IFACE] [SECONDS] POLICY...`.
  Steady-link policy soak comparing `btc_policy_override` policies by link
  events, A2DP delivery (`kB/s`), stalls, and firmware TDMA state without
  toggling Wi-Fi. Use `-P` for true idle `BTC_WIDLE` verification.
- **`btc-h2c-ack-probe.sh`** — `sudo bash scripts/btc-h2c-ack-probe.sh [-d SECONDS] [-N] [FMT:FVER:NOSLOT ...]`.
  Steps through TDMA TLV encodings and records `SET_CX_POLICY` done-ack codes
  (`ret 0` accepted vs `ret 3` refused) alongside live firmware TDMA state.
- **`btc-slot-probe.sh`** / **`btc-slot-ab.sh`** — slot-table TLV accept/refuse
  sweep (`SET_SLOT_TABLE` + `SET_CX_POLICY`) and slot field-order A/B (`0007`).
- **`hci-acl-capture.py`** — `sudo python3 scripts/hci-acl-capture.py <seconds> [outfile] [--hci hci0]`.
  Decoder-free ACL TX recorder on the kernel monitor channel (`HCI_CHANNEL_MONITOR=2`,
  `HCI_DEV_NONE=0xFFFF`), replacing `btmon` (which aborts on BlueZ 5.72 A2DP
  frames). Restricts output paths to the current directory tree (`O_NOFOLLOW`).
- **`analyze-stalls.sh`** — `bash scripts/analyze-stalls.sh <capture-dir|file> [HANDLE]`.
  Scores ACL delivery gaps `> 50 ms`, accumulated starvation, p95, and worst gap.
- **`wifi-health-capture.sh`** + **`analyze-wifi-health.py`** — sample Wi-Fi
  station counters and A2DP state (`RUNNING` vs `SUSPENDED`) to measure the
  Bluetooth-to-Wi-Fi direction.
- **`afh-positive-control.sh`** — `sudo bash scripts/afh-positive-control.sh [IFACE] [HANDLE]`.
  Three-phase AFH comparison (`open` -> `restricted` -> `confined`) using
  `hci-acl-capture.py` + `analyze-stalls.sh`.

## Optional Userspace Layer (`bt-afh-guard` + AAC)

- **`build-aac-plugin.sh`** — builds PipeWire's `libspa-codec-bluez5-aac.so`
  for your exact installed PipeWire version (run as a normal user; rebuild after
  PipeWire upgrades). On Arch Linux, `pipewire-audio` ships AAC natively.
- **`install.sh`** — `sudo bash scripts/install.sh`. Installs `bt-afh-guard`,
  `hci-cmd.py` (`/usr/local/lib/bt-afh-guard/`), hardened systemd unit, and
  the AAC plugin (if built, searching `/usr/lib` and `/usr/lib64`).
- **`bt-afh-guard`** — `--dry-run`, `--status`, `--once`, `--version`, `--help`.
  Overrides go in `/etc/default/bt-afh-guard` (see `systemd/bt-afh-guard.default`).
- **`uninstall.sh`** — removes `bt-afh-guard` and locally built AAC plugin
  (preserving any distro-packaged AAC plugin), and resets host AFH classification.

Full explanation: [`SOLUTION.md`](SOLUTION.md).

## Bluetooth Repair Helpers

Escalating recovery when BlueZ wedges in HFP-only or refuses A2DP:

- **`fix-a2dp.sh`** — restarts `bluetoothd` (clears cached A2DP SEP state).
- **`bt-reset-repair.sh`** — controller power-cycle (`btmgmt power off/on`) + re-pair.
- **`re-pair-device.sh`** — scripted remove/scan/pair/trust/connect.

Pass your device's Bluetooth MAC as the first argument (or `BT_DEV`).

## Operational Notes

- **Upgrading to Linux `v7.3+`:** Mainline `v7.3+` includes `.fcxtdma = 4` and
  `.fcxslots = 2` for RTL8852C `0.27.97.0+`. Run `sudo bash scripts/swap-modules.sh --restore`
  (or remove DKMS per [`dkms/README.md`](../dkms/README.md)) so out-of-tree
  `7.0.13` modules do not shadow the `7.3+` in-tree driver.
- **Unloading `rtw89`:** Always unload all four modules (`rtw89_8852ce`,
  `rtw89_8852c`, `rtw89_pci`, `rtw89_core`) as `swap-modules.sh` does.
- **PipeWire/BlueZ:** Restarting PipeWire/WirePlumber mid-A2DP can wedge
  `bluetoothd` (`Unable to select SEP`); run `fix-a2dp.sh` if that occurs.
- **WirePlumber 0.4.x** ignores `wireplumber.conf.d/*.conf`; use
  `bluetooth.lua.d/*.lua`.
- **`pactl` under `sudo`** cannot access the user session; harnesses verify
  A2DP playback from controller ACL TX packet rates instead.
