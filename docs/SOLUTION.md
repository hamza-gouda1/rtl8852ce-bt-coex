# Optional Userspace Layer — `bt-afh-guard` and PipeWire AAC

**Role & status.** `bt-afh-guard` + PipeWire AAC is an **optional userspace
airtime-reduction and 2.4 GHz channel-avoidance layer**. On RTL8852CE, the
primary cause of A2DP starvation under Wi-Fi load is the Wi-Fi firmware
refusing the driver's `SET_CX_POLICY` H2C (`35/35 ret 3`), which starves A2DP
down to **0–27%** on **both 2.4 GHz and 5 GHz** (`0–7%` on 5 GHz). That
firmware-boundary root cause is fixed in mainline Linux `v7.3+` / patches
`0005`+`0006` (see [ROOT-CAUSE.md](ROOT-CAUSE.md) and
[UPSTREAMING.md](UPSTREAMING.md)).

> **Scope.** Frequency avoidance via AFH cannot prevent shared-antenna TDMA
> starvation (documented in the 2026-11-21 1,099-stall capture and association
> cliff, and fixed by patches `0005`+`0006`). Use this layer if you cannot
> patch a `< 7.3` kernel or want lower 2.4 GHz Bluetooth airtime alongside the
> driver fix.

---

## TL;DR

| Layer | What it does | File |
|---|---|---|
| **bt-afh-guard** (systemd service) | Tells the Bluetooth controller to stop hopping through the frequencies the Wi-Fi link occupies, using a standard HCI command. Follows channel changes and controller resets, starts at boot. | `scripts/bt-afh-guard`, `systemd/bt-afh-guard.service` |
| **AAC codec** for PipeWire | Better audio than SBC-XQ at roughly half the airtime, so less contention on the shared radio. | `scripts/build-aac-plugin.sh` |
| Installer / uninstaller | One command each, never touches the network stack. | `scripts/install.sh`, `scripts/uninstall.sh` |

```bash
# optional, for AAC (needs build deps, see below)
bash scripts/build-aac-plugin.sh
# installs the service (+ AAC plugin if built)
sudo bash scripts/install.sh
```

---

## 1. Why AFH was investigated

Early `btc_info` dumps appeared to show `BT_FW_coex:0` and an empty
`afh_map`. Patch `0003` later proved those were a driver report-parsing
artifact (caused by an MREG length mismatch dropping trailing C2H reports; see
[ROOT-CAUSE.md § Earlier observations](ROOT-CAUSE.md#earlier-observations-superseded)),
and the September policy A/B comparison was retracted once `swap-modules.sh` and
firmware `ret 3` refusals were identified. In the November 8 controlled SBC
rerun, live link maps excluded Wi-Fi overlap in both conditions, preventing an
isolated measurement of the AFH guard's independent contribution.

AFH classification does not have to come from the Wi-Fi firmware. The
Bluetooth Core Specification defines a host command for it:

> **HCI_Set_AFH_Host_Channel_Classification** (OGF 0x03, OCF 0x003F)
> 80-bit field, bit *n* = BT channel *n* (2402 + *n* MHz).
> **1 = unknown (usable), 0 = bad (avoid).** Bit 79 reserved = 0.
> At least 20 channels must remain usable.

The controller combines the host's classification with its own channel
assessment and pushes the resulting hop map to the connected device.

## 2. The bug that hid the fix in v0.1

`scripts/afh-test2.sh` (v0.1) built the mask with the **polarity inverted**.
It set the bits of the *Wi-Fi* channels to 1 and everything else to 0. To the
controller that meant "only the Wi-Fi channels are usable", so the A/B
"masked" phase actually **confined Bluetooth to the Wi-Fi block**. That is the
opposite of the intent, and explains why the v0.1 result was inconclusive.

Two smaller defects in the same script:
- The "clear" step sent an all-zero map (every channel bad). That is invalid
  (fewer than 20 usable channels) and is rejected by the controller, so the
  "unmasked" phase didn't reliably reset anything.
- The "read map" step used opcode `0x03/0x0041`. The correct command is
  **HCI_Read_AFH_Channel_Map**, OGF 0x05 / OCF 0x0006.

All three are fixed in v1.0 (`afh-test2.sh` stays as the A/B experiment;
`bt-afh-guard` is the permanent implementation).

## 3. bt-afh-guard: how it works

Every 5 s the daemon:

1. Finds the connected 2.4 GHz Wi-Fi link via `iw dev <if> info` across all
   interfaces and reads the **center frequency and channel width**. The width
   matters: an HT40 link on channel 11 occupies 2432–2472 MHz, not 2452–2472.
   v0.1 only used the 20 MHz control channel.
2. Adds a 2 MHz guard on each side and converts to BT channels
   (`n = f − 2402`).
3. Builds the 10-byte mask (1 = usable, 0 = avoid), refusing any mask that
   would leave fewer than 20 usable channels (and warning when it does).
4. Sends it **through a verified sender** — `scripts/hci-cmd.py` (or the
   `hcitool` fallback, whose Command Complete dump is parsed): the daemon
   waits for the controller's Command Complete event, so a rejected command
   is logged with its real HCI status ("AFH set rejected: status 0x12")
   instead of a false "sent":
   - immediately when the Wi-Fi block changes (roaming, router channel change),
   - immediately when `hci0` comes back up (controller reset, `bluetoothd`
     restart, resume),
   - and every 60 s anyway, because a controller can reset silently.
5. After every successful set (and every 60 s refresh) it **reads the live
   hop map back** per connected ACL handle
   (`HCI_Read_AFH_Channel_Map`, OGF 0x05 / OCF 0x0006) and logs one line per
   link: `live map handle 4: 34 ch used, 0 overlap with Wi-Fi 2430-2474 MHz`.
   `sudo bash scripts/bt-afh-guard --status` prints the same view on demand.
6. When the 2.4 GHz link disappears, the daemon **holds the last mask for
   30 s** (`HOLD_S`, 0 disables) before sending the all-usable map, so a
   flapping link no longer bounces the controller between restricted and
   open every few seconds. If the link returns on the same block inside the
   window, nothing is sent; a block change re-masks immediately.
7. When Wi-Fi is off or on 5/6 GHz, it sends the all-usable map after the
   hold-down expires.

Worked example (reference laptop, router on channel 11 / 40 MHz):

```
Wi-Fi: channel 11 (2462 MHz), width 40 MHz, center1 2452 MHz
Block to avoid: 2430–2474 MHz  ->  BT channels 28–72
Host mask:      FF FF FF 0F 00 00 00 00 00 7E   (34 channels usable)
```

Hop map the controller then actually used for the headphones (Read AFH Channel
Map):

```
before (pre-0003 parser artifact):  empty / all channels
after  (v1.0):            FF FF FF 00 00 00 00 00 00 60
                          -> channels 0–23 and 77–78 only
```

The controller's own assessment removed a few more edge channels, which is
exactly how host + controller classification is meant to combine.

Configuration overrides (optional) go in `/etc/default/bt-afh-guard`:

```bash
GUARD_MHZ=2     # margin each side of the Wi-Fi block
INTERVAL=5      # check period (s)
REFRESH=60      # forced re-send period (s)
HOLD_S=30       # keep the last mask after a Wi-Fi loss (0 disables the hold-down)
HCI=hci0
```

Invalid values are rejected with a warning and the default applies; a
commented example ships as `systemd/bt-afh-guard.default`.

Check what it would send without root: `bash scripts/bt-afh-guard --dry-run`.
Check what the controller actually uses (root): `sudo bash scripts/bt-afh-guard --status`.

## 4. AAC: better sound *and* less airtime

Many earbuds support AAC (the reference Soundcore P40i advertises SBC + AAC,
no LDAC/aptX). Debian/Ubuntu build PipeWire without AAC because `libfdk-aac`
is non-free, so these earbuds fall back to SBC or SBC-XQ.

| Codec | Typical bitrate | Notes |
|---|---:|---|
| SBC-XQ | ~450–550 kbps | Good quality, heaviest on air |
| SBC | ~330 kbps | Lighter, audibly weaker |
| **AAC** | ~256–320 kbps | As good or better than SBC-XQ, about half the airtime |

On a combo card where every Bluetooth packet competes with Wi-Fi for the same
antenna, airtime is the thing to save. `scripts/build-aac-plugin.sh` builds
**only** the AAC codec plugin from the official PipeWire source of the
**exact** installed version. It links only `libfdk-aac`, `libc` and `libm`.
Then `install.sh` drops it next to the stock codec plugins.

Build dependencies (once):

```bash
sudo apt install build-essential meson ninja-build pkg-config libfdk-aac-dev \
     libdbus-1-dev libsbc-dev libbluetooth-dev libglib2.0-dev libudev-dev
```

After installing, the earbuds show a new top-priority profile
`a2dp-sink: High Fidelity Playback (A2DP Sink, codec AAC)`.

> **Rebuild after a PipeWire upgrade.** The plugin must match the PipeWire
> version. `install.sh` refuses a mismatched build.

## 5. Validation

Reference system: ASUS TUF Gaming F16 (FX608JHR), RTL8852CE (BT USB
0489:e122), Ubuntu 24.04, liquorix 7.0.13, PipeWire 1.2.4, Soundcore P40i on
AAC. 2.4 GHz-only router, channel 11, 40 MHz, signal −68 to −72 dBm (weak,
deliberately hard). Bluetooth flow was sampled every 2 s from the controller's
ACL TX counter. The AAC stream needs ~46–47 packets/s; a stall shows as a drop.

| Test | Wi-Fi load | BT flow | Heard |
|---|---|---|---|
| Wi-Fi idle | — | 46–47 pkts/s | clean |
| Ethernet primary, 40 s flood **over the Wi-Fi radio** to the router | ~1.5 Mbit/s each way, 35% loss | 46 pkts/s steady | clean |
| **Ethernet unplugged**, Wi-Fi only, single download | ~1 Mbit/s | 47 pkts/s steady | clean |
| **Ethernet unplugged**, two parallel downloads | ramping to ~6.5 Mbit/s (link max at this signal) | 47 pkts/s for 16 s, then one ~10 s dip during a Wi-Fi beacon-loss event | **clean throughout** |

The initial baseline with the same headphones logged **488 stalls >50 ms per 10 min**
with Wi-Fi only "idle-ish" (`MEASUREMENTS.md`).

The single counter dip happened together with a Wi-Fi `CTRL-EVENT-BEACON-LOSS`
at −70 dBm, i.e. the shared radio briefly struggling at the edge of range. The
earbuds' buffer covered it and nothing was audible. If dropouts ever become
audible under heavy downloads, the next step is on the router (below).

A later [controlled SBC rerun](MEASUREMENTS.md#controlled-sbc-rerun-2026-11-08)
kept the codec and requested Wi-Fi load fixed. Both host classifications produced
live maps with zero Wi-Fi overlap, even after reconnecting the earbuds. The
rerun therefore could not isolate the benefit of avoiding overlapping channels.

## 6. Router settings that help further

- **Channel width 20 MHz on 2.4 GHz.** A 40 MHz channel blocks 45 of 79 BT
  channels; 20 MHz blocks ~25 and leaves Bluetooth 50+ clean channels.
- **Channel 1 (or 6), away from neighbours.** Less co-channel interference
  means fewer Wi-Fi retransmissions and less airtime.
- **5 GHz Wi-Fi (when TDMA/coex driver fixes are active).** Avoiding 2.4 GHz
  removes cross-channel collisions, **but does not remove shared-antenna
  contention on RTL8852CE**: without patch `0005` / Linux `v7.3+`, 5 GHz under
  25 Mbit/s load still starved A2DP to `0–7%`. With `0005` / `v7.3+`, 5 GHz
  achieves 100% A2DP delivery with `OFF_EQ0`, and `bt-afh-guard` automatically
  restores the all-usable BT map.
- **Signal strength.** At −70 dBm Wi-Fi uses slow rates, so each packet stays
  on air longer and collides more. Closer is better for both radios.

`bt-afh-guard` follows any of these changes automatically.

## 7. Other things found on the reference laptop

These additional issues may affect audio and can be checked on an affected
machine:

- **Regulatory domain "00" (world).** It restricts 5 GHz to passive scan and
  lowers allowed power. Set your country:
  `options cfg80211 ieee80211_regdom=XX` in `/etc/modprobe.d/`.
- **Invalid btusb option.** `options btusb … disable_scopes=1` is not a real
  parameter. The kernel logs `unknown parameter 'disable_scopes' ignored`.
  Keep only `enable_autosuspend=0`.
- **WirePlumber 0.4 ignores `wireplumber.conf.d/*.conf`.** That syntax is for
  0.5+. On 0.4.x use `~/.config/wireplumber/bluetooth.lua.d/*.lua`.
- **Default output.** After reconnecting, check `wpctl status` that the
  earbuds, not the built-in speakers, are the default sink
  (`wpctl set-default <id>`).
- **`[RX_DCK] S1 RXDCK timeout`** in the kernel log appeared only on boots
  where the BT headphones were streaming. It is the Wi-Fi RF calibration
  being disturbed by the shared antenna. A Wi-Fi radio off/on
  (`nmcli radio wifi off; nmcli radio wifi on`) re-runs calibration if Wi-Fi
  then fails its 4-way handshake.
- **VPNs (e.g. Cloudflare WARP) are not involved.** Coexistence happens far
  below IP. Note that some ISPs block 1.1.1.1/8.8.8.8 directly, which breaks
  WARP's DNS-only mode. Its full-tunnel mode works.

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Earbuds connect but only "Headset Head Unit" (phone quality), log says `a2dp-sink profile connect failed: Device or resource busy` / `Unable to select SEP` | `bluetoothd` wedged its A2DP state, typically after PipeWire/WirePlumber was restarted mid-stream | `sudo systemctl restart bluetooth`, then reconnect (`scripts/fix-a2dp.sh` does the full sequence). Avoid restarting PipeWire while audio plays. |
| No AAC profile after install | Plugin not loaded yet | Earbuds into the case, `sudo systemctl restart bluetooth`, take them out |
| Is the guard working? | — | `journalctl -t bt-afh-guard` shows `avoiding A-B MHz; mask: …` at each change plus one `live map handle N: …` line per link after every send; `sudo bash scripts/bt-afh-guard --status` prints backend, Wi-Fi block, host mask and live maps on demand; `install.sh` prints the live link map |
| Journal shows `AFH set rejected: status 0x…` | The controller refused the classification (transport now verified) | Check the status name in the log; with `HCI=` pointing at the wrong controller the command is rejected — fix `HCI` in `/etc/default/bt-afh-guard` |
| `live map handle N: read failed` in the journal | The read-back could not enumerate links or the read was rejected | Needs an ACL link (connect a device); enumeration uses `hcitool con` or `hci-cmd.py --list-conns` |
| Stutter returns after a router change | Nothing needed; the guard re-sends within 5 s | Check the journal line shows the new block |

## 9. Uninstall & Upgrading to Linux `v7.3+`

```bash
sudo bash scripts/uninstall.sh
```

This removes the service and locally built AAC plugin (leaving any distro-owned
package intact) and resets the controller to "all channels usable". If you
also installed out-of-tree kernel modules on a `< 7.3` kernel, restore stock
modules with `sudo bash scripts/swap-modules.sh --restore` or remove DKMS per
[`dkms/README.md`](../dkms/README.md#4-upgrading-to-mainline-linux-v73-end-of-life-removal).

---

*Fix, implementation, measurements and documentation: Hamza Gouda.*
