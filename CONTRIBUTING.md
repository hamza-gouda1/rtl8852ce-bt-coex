# Contributing

Telemetry and verification results across additional RTL8852CE (and sibling
RTL8852B/8851B/8922A) laptops and access points are the most valuable
contributions.

## Submitting Hardware Diagnostics

Run the read-only collector (`scripts/coex-diag.sh` automatically scrubs MACs,
SSIDs, hostnames, and RFC1918/campus IPs before saving):

```bash
sudo bash scripts/coex-diag.sh -o diag-report.txt
```

If you built the instrumented `0001`–`0006` driver on a `< 7.3` kernel, also
attach `btc_h2c_ack` probe output:

```bash
sudo bash scripts/btc-h2c-ack-probe.sh 0:-1:N 7:4:N
```

What helps most:
- Kernel version (`uname -r`) and WL firmware version (`WL_FW:` or `dmesg`)
- PCI/USB IDs (`10ec:c852`, BT USB ID)
- `fcxtdma[x/y]`, `[tdma_policy]`, and whether `0:-1:N` shows `ret3` while `7:4:N` shows `ret0`
- AP band (`2.4 GHz` vs `5 GHz` / `6 GHz`) and channel width (`20`/`40`/`80 MHz`)

Open a [Hardware Report](.github/ISSUE_TEMPLATE/hardware_report.yml) issue and
review the output before uploading.

## Bug Reports & Audio Captures

- Attach failure diagnostics written by the script (e.g. `swap-failure.log` or
  `coex-diag.sh` output).
- For Bluetooth audio stutter measurements, use `scripts/hci-acl-capture.py` +
  `scripts/analyze-stalls.sh` (or `scripts/coex-aba.sh`), which replace
  `btmon` on systems where `btmon` aborts on BlueZ A2DP streams.

## Patch & Script Standards

- Kernel patches in `patches/` must pass `scripts/checkpatch.pl --strict --no-tree`,
  apply cleanly via `git am` (with `wifi: rtw89:` subject prefix and
  `Signed-off-by:` above `---`), and build cleanly with `W=1`.
- Shell scripts must pass `shellcheck` (default severity) and `bash -n`, use
  `SCRIPT_DIR`-anchored paths, never embed proprietary firmware blobs, and
  sanitize PII in any committed `data/` or `tests/fixtures/` files.
- Run `./tests/run.sh` before submitting pull requests.
