# DKMS Setup for Pre-7.3 Kernels

This directory provides a DKMS configuration template (`dkms.conf`) for building
the patched `rtw89` kernel modules (`rtw89_core`, `rtw89_pci`, `rtw89_8852c`,
`rtw89_8852ce`) into `/updates/dkms` so kernel upgrades within `< 7.3` retain
the coexistence fix without modifying stock `/lib/modules/<kver>/kernel/` files.

Because `rtw89` internal `mac80211`/`cfg80211` interfaces change across kernel
releases, this repository does not vendor kernel C files or proprietary firmware
blobs. Prepare the DKMS source tree from your distribution's matching kernel
source (`linux-source` / `kernel.org` tarball) for your kernel series.

## 1. Prepare `/usr/src/rtw89-8852ce-coex-2.0.0`

```bash
KMAJMIN=$(uname -r | grep -oE '^[0-9]+\.[0-9]+(\.[0-9]+)?')
SRC_DIR=/usr/src/rtw89-8852ce-coex-2.0.0

# Extract drivers/net/wireless/realtek/rtw89 from your matching kernel source
# tarball (e.g. linux-${KMAJMIN}.tar.xz) into a temporary directory, then:
cd /path/to/linux-source
for p in /path/to/rtl8852ce-bt-coex/patches/000[1-6]-*.patch; do
  git apply "$p" || patch -p1 < "$p"
done

sudo mkdir -p "$SRC_DIR"
sudo cp -a drivers/net/wireless/realtek/rtw89/. "$SRC_DIR/"
sudo cp /path/to/rtl8852ce-bt-coex/patches/Makefile "$SRC_DIR/Makefile"
sudo cp /path/to/rtl8852ce-bt-coex/dkms/dkms.conf "$SRC_DIR/dkms.conf"
```

> **Minimal fix without debugfs/knobs:** if your kernel already enables
> `CONFIG_CFG80211_DEBUGFS` and you only want the firmware-encoding + PS-TDMA
> fix, apply `0003` (or its `_chk_btc_report` hunk) + `0005` + `0006` instead.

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
RTL8852C firmware `0.27.97.0+`. `dkms.conf` sets
`BUILD_EXCLUSIVE_KERNEL="^([0-6]\.|7\.[0-2]\.)"` so DKMS skips `7.3+`
kernels automatically. Once you no longer boot `< 7.3` kernels, remove the DKMS
package cleanly:

```bash
sudo dkms remove rtw89-8852ce-coex/2.0.0 --all
sudo rm -rf /usr/src/rtw89-8852ce-coex-2.0.0
sudo depmod -a
```
