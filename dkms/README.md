# DKMS Setup for Pre-7.3 Kernels

This directory provides a DKMS configuration template (`dkms.conf`) for building
the patched `rtw89` kernel modules (`rtw89_core`, `rtw89_pci`, `rtw89_8852c`,
`rtw89_8852ce`) into `/updates/dkms` so kernel point updates within your
prepared `< 7.3` `MAJOR.MINOR` series retain the coexistence fix without
modifying stock `/lib/modules/<kver>/kernel/` files.

Because `rtw89` internal `mac80211`/`cfg80211` and `debugfs` interfaces change
across kernel series (for example, `struct debugfs_short_fops` and
`ieee80211_emulate_switch_vif_chanctx` on Linux `7.0`), this repository does
not vendor kernel C files or proprietary firmware blobs. Prepare the DKMS
source tree from your distribution's matching kernel source (`linux-source` /
`kernel.org` tarball) and pin `BUILD_EXCLUSIVE_KERNEL` to that exact
`MAJOR.MINOR` series so DKMS skips co-installed fallback kernels (such as
Ubuntu LTS `6.8`) cleanly instead of breaking `dpkg`/APT updates.

## 1. Prepare `/usr/src/rtw89-8852ce-coex-2.0.0`

```bash
KSERIES=$(uname -r | grep -oE '^[0-9]+\.[0-9]+')
if [ "$(printf '7.3\n%s\n' "$KSERIES" | sort -V | head -n1)" = "7.3" ]; then
  echo "Kernel series $KSERIES >= 7.3 already includes patches 0005/0007 upstream." >&2
  exit 1
fi
KSERIES_RE="^${KSERIES//./\\.}\\."
SRC_DIR=/usr/src/rtw89-8852ce-coex-2.0.0

# Extract drivers/net/wireless/realtek/rtw89 from your matching kernel source
# tarball (e.g. linux-${KSERIES}.tar.xz) into a temporary directory, then:
cd /path/to/linux-source
for p in /path/to/rtl8852ce-bt-coex/patches/000[1-6]-*.patch; do
  git apply "$p" || patch -p1 < "$p"
done

sudo mkdir -p "$SRC_DIR"
sudo cp -a drivers/net/wireless/realtek/rtw89/. "$SRC_DIR/"
sudo cp /path/to/rtl8852ce-bt-coex/patches/Makefile "$SRC_DIR/Makefile"
sudo cp /path/to/rtl8852ce-bt-coex/dkms/dkms.conf "$SRC_DIR/dkms.conf"
sudo sed -i "s|^BUILD_EXCLUSIVE_KERNEL=.*|BUILD_EXCLUSIVE_KERNEL=\"${KSERIES_RE}\"|" "$SRC_DIR/dkms.conf"
```

> **Minimal fix without debugfs/knobs:** if your kernel already enables
> `CONFIG_CFG80211_DEBUGFS` and you only want the firmware-encoding + PS-TDMA
> fix, apply `0003` (or its `_chk_btc_report` hunk) + `0005` + `0006` instead.

> **Upgrading across pre-`7.3` minor series:** when moving to a new minor
> series (for example `7.0` to `7.1` or `7.2`), re-extract and re-patch `rtw89`
> from that series' kernel source and update `BUILD_EXCLUSIVE_KERNEL` to match
> (`^7\.1\.`, `^7\.2\.`, etc.). Do not use a wildcard across multiple minor
> series.

## 2. Build and Install via DKMS

```bash
sudo dkms add -m rtw89-8852ce-coex -v 2.0.0
sudo dkms build -m rtw89-8852ce-coex -v 2.0.0
sudo dkms install -m rtw89-8852ce-coex -v 2.0.0
sudo depmod -a
```

Check status and module resolution:

```bash
dkms status rtw89-8852ce-coex
modinfo -n rtw89_core rtw89_pci rtw89_8852c rtw89_8852ce
```

All four paths should resolve under `updates/dkms/` (or `extra/` depending on
distribution) after a reboot or module reload.

## 3. UEFI Secure Boot / MOK Signing

On Secure Boot systems, DKMS automatically signs built modules with its MOK key
(`/var/lib/dkms/mok.pub` on Ubuntu/Debian or `/etc/pki/akmods/` on Fedora).
If `mokutil --sb-state` reports `SecureBoot enabled` and `mok.pub` is not yet
enrolled in firmware:

```bash
sudo mokutil --import /var/lib/dkms/mok.pub
```

Reboot once and complete the blue MokManager enrollment prompt using the
one-time password you entered. Do **not** disable Secure Boot.

## 4. Upgrading to Mainline Linux v7.3+ (End-of-Life Removal)

Mainline Linux `v7.3+` already includes `.fcxtdma = 4` and `.fcxslots = 2` for
RTL8852C firmware `0.27.97.0+`. Because `dkms.conf` pins
`BUILD_EXCLUSIVE_KERNEL` to the prepared `< 7.3` `MAJOR.MINOR` series (default
`^7\.0\.`), DKMS skips both `7.3+` kernels and co-installed fallback kernels
(such as Ubuntu LTS `6.8`) automatically. Once you no longer boot `< 7.3`
kernels, remove the DKMS package cleanly:

```bash
sudo dkms remove rtw89-8852ce-coex/2.0.0 --all
sudo rm -rf /usr/src/rtw89-8852ce-coex-2.0.0
sudo depmod -a
```

## 5. Recovering from Fallback-Kernel `dpkg` Failures

If an earlier installation used a broad `BUILD_EXCLUSIVE_KERNEL` regex and
failed while configuring a co-installed fallback kernel (for example
`linux-image-6.8.0-*` failing on `struct debugfs_short_fops` or
`ieee80211_emulate_switch_vif_chanctx`), tighten `dkms.conf` to your prepared
kernel series, clear the stale build directory, and finish configuring `dpkg`:

```bash
sudo install -m 0644 /path/to/rtl8852ce-bt-coex/dkms/dkms.conf /usr/src/rtw89-8852ce-coex-2.0.0/dkms.conf
sudo rm -rf /var/lib/dkms/rtw89-8852ce-coex/2.0.0/build
sudo dpkg --configure -a
dpkg --audit
```

(If your prepared source tree targets a series other than `7.0`, adjust
`BUILD_EXCLUSIVE_KERNEL` in `/usr/src/rtw89-8852ce-coex-2.0.0/dkms.conf` to
`^<MAJOR>\.<MINOR>\.` before running `sudo dpkg --configure -a`.)
