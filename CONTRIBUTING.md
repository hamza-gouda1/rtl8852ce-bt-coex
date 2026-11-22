# Contributing

The single most valuable contribution is **telemetry from hardware we
haven't seen yet**.

## The gold: `btc_info` dumps

If you have an RTL8852CE (or 8852B/8851B — the policy-encoding problem may
be family-wide), build patches 0001-0004 against your kernel source and
post:

```bash
sudo cat /sys/kernel/debug/rtw89/btc_info > btc_info-<laptop-model>.txt
sudo bash scripts/btc-h2c-ack-probe.sh 0:-1:N 7:4:N
```

What matters: the `WL_FW:` and `fcxtdma[x/y]` values, the `[tdma_policy]`
line, and whether the probe shows `ret3` for the stock encoding and `ret0`
for the v7/version-4 one. (`BT_FW_coex:0` and an empty `afh_map` without
patch 0003 are a parsing artifact.) Attach it to an issue with your laptop
model, kernel version, and `linux-firmware` package version.

## Bug reports

- Run the failing script with its built-in diagnostics (most scripts write
  logs on failure) and attach them.
- For audio-stutter reports: a `scripts/capture-10min.sh` run during
  actual stutter is worth a thousand "it stutters sometimes".

## Patch guidelines

- Patches target the vanilla kernel.org source for the version named in
  the filename; each patch must apply with `patch -p1` from the kernel
  root and be verified against a real build.
- Match upstream style; explain *why* in the commit message, *what
  broke* without it.

## Code style

Scripts are POSIX-leaning bash with `set -u`, SCRIPT_DIR-anchored paths,
and full-set verification for any destructive operation. Every script
that modifies system state must back up and be able to roll back.
