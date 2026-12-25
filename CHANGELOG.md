# Changelog

All notable changes to this project are documented here.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Fixed
- Tightened `dkms/dkms.conf` `BUILD_EXCLUSIVE_KERNEL` from
  `^([0-6]\.|7\.[0-2]\.)` to `^7\.0\.` so DKMS pins prepared Linux `7.0`
  sources to their matching `MAJOR.MINOR` series and skips co-installed
  fallback kernels (such as Ubuntu `6.8.0-*`) cleanly instead of failing
  `dpkg`/APT updates on `struct debugfs_short_fops` and
  `ieee80211_emulate_switch_vif_chanctx`. Updated `dkms/README.md` with
  automatic series pinning and fallback-kernel `dpkg` recovery steps, and
  added `BUILD_EXCLUSIVE_KERNEL` regex assertions to `tests/run.sh`.

## [2.0.0] - 2026-12-07

### Found
- Root cause of the missing time-division on RTL8852C: the Wi-Fi firmware
  refuses every stock `SET_CX_POLICY` H2C (done-ack ret 3; 17/17 on
  0.27.125.0, 18/18 on 0.27.129.4); only the v7 TLV header with version 4
  is accepted. The earlier "BT coex v0" finding was a report-parser
  artifact. On a phone hotspot (mild cliff) patch 0005 restored A2DP
  delivery from 68%/90% to 100%/100% of the Wi-Fi-off level.
- Under a 25 Mbit/s Wi-Fi load the stock driver delivers 0-27% of the
  Wi-Fi-off A2DP rate on three APs, 5 GHz included: the cliff is not
  2.4-GHz-only. Patch 0005 delivers 100% on 5 GHz under the same load.
- With patch 0005, the A2DP policy for idle Wi-Fi (`AUTO_TD20B1`, TDMA
  without the null-frame power-save handshake) got the station
  deauthenticated every 8-9 s by a campus AP. The PS-TDMA variants
  delivered 98-100% on 2.4 GHz under load with the link up.

- Mainline Linux v7.3+ (since v7.3-rc1) has an RTL8852C ver_defs entry for
  firmware 0.27.97+ with `.fcxtdma = 4` and `.fcxslots = 2`: the encodings
  found accepted here. Its idle A2DP policy is still `AUTO_TD20B1`
  (source reading of rtw-next, 2026-11-23; not run).

### Added
- `patches/0003`: keep parsing firmware reports after a length-mismatched
  one; TDMA diagnostic knobs (`btc_rpt_wl_all`, `btc_tdma_fmt`,
  `btc_tdma_fver`, `btc_policy_no_slot`); `patches/Makefile` now builds
  with `CONFIG_RTW89_DEBUGMSG`.
- `patches/0005`: send the RTL8852C TDMA policy in the accepted encoding.
- `patches/0006`: use `PAUTO_TD50B1` for A2DP while Wi-Fi is idle (the
  build selects it, verified by firmware readback; not yet verified on the
  AP that dropped the station).
- `patches/0007` (diagnostic): slot-table TLV knobs. Only the 3-byte
  header with version 2 is accepted; `SET_SLOT_TABLE` is refused too.
- `scripts/btc-slot-probe.sh`, `scripts/btc-slot-ab.sh`: slot-TLV accept
  sweep and an effect A/B on a link held up; `scripts/link-soak.sh`:
  policies compared by link loss without radio toggling.
- `scripts/coex-aba.sh`: A/B/A harness for the association cliff, with
  btc_info, ping, guard journal and firmware done-acks per window;
  `-l down|udp` loads Wi-Fi (parallel downloads or a UDP flood to the
  gateway) during associated windows and records the load's kB/s; `-L`
  caps the udp load; the last column counts link events per capture;
  `assoc-pauto` / `assoc-pauto50` force the PS-TDMA policies.
- `scripts/btc-h2c-ack-probe.sh`: firmware accept/refuse codes for the
  coex policy command per TDMA encoding.
- `scripts/wifi-fw-override.sh`: run an upstream `rtw8852c_fw-2.bin` from
  `/lib/firmware/updates/`.

### Fixed
- `patches/0004`: patch 0001 never removed its root-level debugfs dir, so
  any module reload left a dir whose reads oopsed the kernel.
- `swap-modules.sh` only reloaded when an out-of-tree build was installed,
  so rebuilt modules were never installed; it now copies changed modules,
  takes the build and work directories as arguments, and refuses a debugfs
  dir that this load did not create.
- `scripts/analyze-stalls.sh`: scores a capture against the 488-stall
  baseline metric (gaps > 50 ms of the busiest ACL TX handle), reading both
  decoded-btmon text and the native recorder format; includes accumulated
  starvation, p95 and worst gap.
- `scripts/hci-acl-capture.py`: decoder-free ACL TX recorder on the kernel
  (btmon aborted with a glibc fortify error while decoding A2DP on bluez 5.72;
  `hci-acl-capture.py` handles both mainline and pre-3.5 monitor opcode numbering,
  validates output paths with `O_NOFOLLOW`, and fixes header/data length filtering).
- **2.4 GHz 40 MHz verification on `0006` + `0007` (2026-12-07):** verified on
  `linux 7.0.13`, WL FW `0.27.129.4`, channel 3 / 40 MHz (`home-ap-2g`), Soundcore
  P40i A2DP + `bt-afh-guard`: `100%` delivery (`65.1 kB/s`), `0` stalls > 50 ms,
  `0` link events under both idle Wi-Fi and 25 Mbit/s UDP load (ping `0%` loss).
  Observed `dm_error_map:0x100` (`BTC_DCNT_TDMA_NONSYNC`) when changing W1 slot
  duration on `fcxslots = 1` builds, explaining why mainline `v7.3+` pairs
  `.fcxtdma = 4` with `.fcxslots = 2`.

### Changed & Hardened
- Regenerated `patches/0001`–`0007` via `git format-patch` against Linux `7.0.13`
  with strict `checkpatch.pl` compliance, `%p`/`PTR_ERR_OR_ZERO` safety, `kfree`
  and bounds fixes in `0001`, `READ_ONCE()`/`U16_MAX`/`U8_MAX` in `0002`–`0003`,
  a dedicated `{RTL8852C, 0.27.97.0}` `ver_defs` entry (`fcxtdma = 4`) in `0005`,
  and a `BUILD_BUG_ON` union size guard + `fcxslots` fix in `0007` (`W=1` clean).
- Added upstream `rtw-next` RFC patch (`patches/upstream/0001-...`), `dkms/dkms.conf`
  with `BUILD_EXCLUSIVE_KERNEL="^([0-6]\.|7\.[0-2]\.)"`, `dkms/README.md`, and
  `docs/UPSTREAMING.md`.
- Added `scripts/coex-diag.sh` (read-only diagnostics collector) and
  `scripts/sanitize-telemetry.py` (stdlib PII scrubber for text and `.gz` logs).
- Hardened `scripts/swap-modules.sh` (`--restore`, `>= 7.3` guard, Secure Boot MOK
  check, auto interface detection, `.ko`/`.ko.xz`/`.ko.zst`, `trap '' HUP`),
  `scripts/install.sh` / `uninstall.sh` (`DEST_DIR`, `/usr/lib64`, package-owned AAC
  guard), `scripts/bt-afh-guard` (`2.0.0`, `hci-cmd.py --list-conns`), and capture
  harnesses; replaced legacy `btmon` use in `scripts/afh-positive-control.sh`.
- Replaced ad-hoc docs/CI with cohesive root-cause docs, Mermaid diagrams, a
  `1280x640` social preview (`docs/img/social-preview.{svg,png}`), `patch-and-hygiene`
  CI checks, release asset workflow, and expanded unit tests (`117` checks).
- Scrubbed MACs, SSIDs, hostnames, and IPs across `data/` and `tests/fixtures/`,
  and archived the 2026-11-21 ACL trace as `data/guard-active-20261121-acl.txt.gz`.

### Removed
- Obsolete legacy scripts (`capture-10min.sh`, `afh-test2.sh`, `btc-policy-test.sh`)
  and `.github/dependabot.yml` (workflow dependencies updated manually).

## [1.1.1] - 2026-11-20

### Fixed
- `install.sh` used `systemctl enable --now`, which leaves an already-running
  daemon untouched. Upgrades therefore kept running the old in-memory copy
  under the old, unhardened unit. The installer now restarts the service and
  prints only the log lines written by the restarted daemon. Before, it
  printed the last journal line, which could be left over from the old
  process.

### Verified
- On the reference laptop, the restarted 1.1.1 daemon ran under the hardened
  unit with only `CAP_NET_ADMIN` and `CAP_NET_RAW`, and `NoNewPrivileges` set.
  It programmed the channel-1 / 20 MHz mask through `hci-cmd.py`, and the
  controller accepted it with status 0x00.

## [1.1.0] - 2026-11-20

### Added
- `scripts/bt-afh-guard`: verified sends — every command goes through
  `scripts/hci-cmd.py` (stdlib-only raw HCI sender that waits for the
  controller's Command Complete event and exits with its status byte) or a
  `hcitool` fallback that parses the status from the dump; the daemon logs
  the real HCI status on rejection.
- `scripts/bt-afh-guard --status` (root): backend, Wi-Fi block, host mask and
  the live AFH hop map of every connected link with its Wi-Fi overlap.
- Live-map readback: after every successful set and refresh, each connected
  ACL handle is read with `HCI_Read_AFH_Channel_Map` and logged as one
  compact line (`live map handle 4: 34 ch used, 0 overlap with Wi-Fi …`).
- Hold-down: when the 2.4 GHz link drops, the last mask is kept for `HOLD_S`
  (default 30 s, 0 disables) instead of immediately clearing, so flapping
  links no longer bounce the controller between restricted and open; state
  transitions are logged, not every tick.
- `--version`, `--help`, `--once`; config validation for
  `/etc/default/bt-afh-guard` (out-of-range values are rejected with a
  warning and the default applies); `systemd/bt-afh-guard.default` example.
- Dependency-free test suite (`tests/run.sh` plus a Python unittest suite for `hci-cmd.py`) covering the mask
  logic against recorded iw fixtures, the verified sender (both backends via
  stubs), live-map parsing and the hold-down state machine; CI workflow
  renamed to `ci` with a tests job.
- `scripts/wifi-health-capture.sh` + `scripts/analyze-wifi-health.py`: sample
  Wi-Fi link health + A2DP transport state every 2 s and compare beacon
  loss / retries / disconnects while audio plays vs is suspended — the
  Bluetooth → Wi-Fi direction, previously unmeasured.
- `scripts/afh-positive-control.sh`: three-phase positive control (open →
  restricted → confined) that deliberately confines Bluetooth to the Wi-Fi
  block to test whether overlap itself produces stalls — the causal test the
  controlled rerun could not provide.
- Hardened systemd unit (documented sandboxing: `CAP_NET_RAW`+`CAP_NET_ADMIN`
  only, `NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`,
  `ProtectKernelTunables`, `ProtectControlGroups`,
  `RestrictAddressFamilies=AF_BLUETOOTH AF_NETLINK AF_UNIX`).
- Channel-map figure in the README (`docs/img/afh-channel-map.svg`), drawn
  from the measured AFH maps in `docs/MEASUREMENTS.md`.
- shellcheck CI workflow.
- `LICENSES/` with the full GPL-2.0 and BSD-3-Clause texts; SPDX headers in
  every script and the systemd unit.

### Changed
- Bound the diagnosis and workaround claims to the single-laptop measurements
  and the controlled rerun, which could not isolate the AFH guard's effect.
- `scripts/re-pair-p40i.sh` is now `scripts/re-pair-device.sh`. It and
  `fix-a2dp.sh` and `bt-reset-repair.sh` take the device's Bluetooth address
  as an argument (or `BT_DEV`) instead of a hardcoded one.
- `LICENSE` now holds the full GPL-2.0 text, so GitHub detects it; the
  per-folder licensing is in `LICENSES/README.md`.
- install.sh detects the controller via `/sys/class/bluetooth/$HCI` plus a
  verified probe (no hard `hciconfig` dependency), installs `hci-cmd.py` to
  `/usr/local/lib/bt-afh-guard/`, and prints installed vs repo daemon
  version, warning before replacing an older copy.
- uninstall.sh resets the classification through the verified sender and
  reports the actual HCI status.

### Fixed
- shellcheck warnings in `afh-test2.sh` (unused variable), `capture-10min.sh`
  and `swap-modules.sh`.
- `bt-afh-guard` no longer logs "sent" when the controller rejected the
  classification (hcitool's exit status does not reflect the HCI status
  byte).
- Only the first wireless interface was considered; the 2.4 GHz blocks of
  all interfaces are now unioned, and links without a `center1` field fall
  back to the control frequency (over-blocking one side, never under-blocking).
- A Wi-Fi block that would leave fewer than 20 usable channels now produces
  a warning instead of a silent all-usable send.
- SC2086 (mask word-splitting) annotated with a justified disable directive.

## [1.0.0] - 2026-10-23

Workaround validated on one laptop with Wi-Fi as the only link under
saturating download load and clean A2DP audio. See `docs/SOLUTION.md`.

### Added
- `scripts/bt-afh-guard` + `systemd/bt-afh-guard.service`. A persistent
  direct-AFH daemon:
  - reads the live Wi-Fi center frequency **and channel width**,
  - programs `HCI_Set_AFH_Host_Channel_Classification`,
  - re-sends on channel change, controller reset/`bluetoothd` restart, and every 60 s,
  - clears the mask when Wi-Fi leaves 2.4 GHz.
  - Includes `--dry-run`; overrides go in `/etc/default/bt-afh-guard`.
- `scripts/build-aac-plugin.sh`: builds PipeWire's AAC Bluetooth codec
  (`libspa-codec-bluez5-aac.so`) from the official source of the exact
  installed PipeWire version. That gives better sound than SBC-XQ at about
  half the airtime.
- `scripts/install.sh` / `scripts/uninstall.sh`: one-command install and
  removal. They never touch the network stack. The installer refuses an AAC
  build that doesn't match the installed PipeWire.
- `docs/SOLUTION.md`: how the fix works, validation results, router
  recommendations, related findings, and troubleshooting.

### Fixed
- `scripts/afh-test2.sh`: **AFH mask polarity was inverted** (Wi-Fi channels
  were marked usable and every other channel bad). That confined Bluetooth to
  the Wi-Fi block, the opposite of the intent, and explains the inconclusive
  v0.1 A/B result. Also fixed:
  - "Read AFH map" now uses the correct opcode (OGF 0x05 / OCF 0x0006 instead of 0x03 / 0x0041).
  - The "clear" step restores all channels instead of sending an invalid all-zero map.
- `CITATION.cff`: repository URL now points to the actual repository.

### Changed
- README: "Just fix it" quick start, v1.0 status, updated roadmap and FAQ.

## [0.1.0] - 2026-09-18

### Added
- Patch 0001: rtw89 debugfs coex telemetry on kernels without
  `CONFIG_CFG80211_DEBUGFS` (liquorix et al.) — mounts the tree without
  the wiphy debugfs dir and provides local replacements for the cfg80211
  locked debugfs helpers.
- Patch 0002: live coex policy tuning via module parameters
  `btc_policy_override` and `btc_w1_dur_ms` (runtime, per-A2DP-action).
- `scripts/swap-modules.sh` — verified 4-module swap with automatic
  rollback (explicit full-set unload; stock modules never deleted).
- `scripts/capture-10min.sh` — 600 s correlated capture: HCI trace,
  traffic/signal sampling, `btc_info` coex state every 5 s.
- `scripts/btc-policy-test.sh` — five-phase policy A/B with per-phase
  Bluetooth stall counts.
- `scripts/afh-test2.sh` — direct-AFH HCI workaround: computes the BT
  channel mask from the live Wi-Fi frequency, applies it via
  `Set AFH Host Channel Classification`, A/B-tests with capture.
- `scripts/fix-a2dp.sh`, `bt-reset-repair.sh`, `re-pair-p40i.sh` —
  escalating repair kit for wedged A2DP/HFP speaker states.
- `docs/` — root-cause analysis with telemetry evidence, full
  measurement tables, usage guide with hard-won gotchas.
- `data/` — raw btc_info telemetry (121 snapshots) and traffic log.

### Known limitations
- The direct-AFH workaround is demonstrated end-to-end but not yet
  stress-validated under sustained Wi-Fi download load.
- AFH mask is not yet persistent across reconnects/channel changes.
- Control H2C features unsupported by Wi-Fi firmware 0.27.129.4
  (`fcxslots`, `fcxbtafh`, …) cannot be restored from the driver side.

[Unreleased]: https://github.com/hamza-gouda1/rtl8852ce-bt-coex/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/hamza-gouda1/rtl8852ce-bt-coex/compare/v1.1.1...v2.0.0
[1.1.1]: https://github.com/hamza-gouda1/rtl8852ce-bt-coex/releases/tag/v1.1.1
