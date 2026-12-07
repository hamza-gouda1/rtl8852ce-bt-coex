# SPDX-License-Identifier: GPL-2.0-only
"""Unit tests for scripts/sanitize-telemetry.py (stdlib unittest)."""

import gzip
import importlib.util
import pathlib
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "sanitize-telemetry.py"
spec = importlib.util.spec_from_file_location("sanitize_telemetry", SCRIPT)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


class SanitizeTelemetry(unittest.TestCase):
    def test_scrubs_macs_ssids_ips_host_without_touching_metrics(self):
        sample = (
            "# coex-aba 20261122-145135 iface=wlp108s0 ssid=Hamza Gouda ps0=off\n"
            "\tSSID: Beanos\n"
            "\taddr ac:f2:3c:c4:f9:41\n"
            "Connected to 54:1f:8d:7a:94:0a (on wlp108s0)\n"
            "Nov 22 14:51:01 hamza-gouda-ASUS-TUF-Gaming-F16-FX608JHR-FX608JHR kernel: WL_FW:0.27.129.4\n"
            "64 bytes from 192.168.1.1: icmp_seq=1 ttl=64 time=12.4 ms\n"
            "64 bytes from 10.10.64.1: icmp_seq=2 ttl=64 time=15.0 ms\n"
            "04-assoc | 65.1 kB/s | 0 | 0xFF 0xFF 0x00 0x7F | 02:00:00:00:00:01\n"
        )
        cleaned = mod.scrub_text(sample)
        self.assertNotIn("Hamza Gouda", cleaned)
        self.assertNotIn("Beanos", cleaned)
        self.assertNotIn("ac:f2:3c:c4:f9:41", cleaned)
        self.assertNotIn("54:1f:8d:7a:94:0a", cleaned)
        self.assertNotIn("hamza-gouda-ASUS", cleaned)
        self.assertNotIn("192.168.1.1", cleaned)
        self.assertNotIn("10.10.64.1", cleaned)
        self.assertIn("phone-hotspot", cleaned)
        self.assertIn("cafe-ap-2g", cleaned)
        self.assertIn("xx:xx:xx:xx:xx:xx", cleaned)
        self.assertIn("linux-host", cleaned)
        self.assertIn("192.0.2.1", cleaned)
        self.assertIn("192.0.2.2", cleaned)
        # Firmware versions, metrics, hex masks, and doc MACs stay intact
        self.assertIn("WL_FW:0.27.129.4", cleaned)
        self.assertIn("65.1 kB/s", cleaned)
        self.assertIn("0xFF 0xFF 0x00 0x7F", cleaned)
        self.assertIn("02:00:00:00:00:01", cleaned)

    def test_scrub_gz_file_in_place(self):
        with tempfile.TemporaryDirectory() as td:
            p = pathlib.Path(td) / "kernel.txt.gz"
            with gzip.open(p, "wt", encoding="utf-8") as fh:
                fh.write("Nov 22 01:02:03 my-laptop kernel: addr aa:bb:cc:dd:ee:ff\n")
            changed = mod.scrub_file(str(p), extra_hosts=("my-laptop",))
            self.assertTrue(changed)
            with gzip.open(p, "rt", encoding="utf-8") as fh:
                out = fh.read()
            self.assertIn("linux-host", out)
            self.assertIn("xx:xx:xx:xx:xx:xx", out)
            self.assertNotIn("aa:bb:cc:dd:ee:ff", out)


if __name__ == "__main__":
    unittest.main()
