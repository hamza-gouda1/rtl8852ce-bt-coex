# SPDX-License-Identifier: GPL-2.0-only
"""Unit tests for scripts/analyze-wifi-health.py (stdlib unittest)."""

import importlib.util
import io
import math
import pathlib
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "analyze-wifi-health.py"
spec = importlib.util.spec_from_file_location("analyze_wifi_health", SCRIPT)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


class PerSampleDeltas(unittest.TestCase):
    def test_deltas_and_reset_clamping(self):
        rows = [
            {"ts": "10.0", "a2dp": "RUNNING", "tx_retries": "100", "tx_failed": "1", "beacon_loss": "0", "rx_drop_misc": "0", "tx_kbits": "72000", "rx_kbits": "72000", "wifi_event": ""},
            {"ts": "12.0", "a2dp": "RUNNING", "tx_retries": "110", "tx_failed": "3", "beacon_loss": "1", "rx_drop_misc": "2", "tx_kbits": "65000", "rx_kbits": "65000", "wifi_event": "BEACON-LOSS"},
            {"ts": "14.0", "a2dp": "SUSPENDED", "tx_retries": "5", "tx_failed": "0", "beacon_loss": "0", "rx_drop_misc": "0", "tx_kbits": "72000", "rx_kbits": "72000", "wifi_event": ""},
        ]
        out = mod.per_sample_deltas(rows)
        self.assertEqual(len(out), 3)
        self.assertEqual(out[0]["tx_retries"], 0)
        self.assertEqual(out[1]["tx_retries"], 10)
        self.assertEqual(out[1]["tx_failed"], 2)
        self.assertEqual(out[1]["dt"], 2.0)
        # Counter reset clamps negative delta to 0
        self.assertEqual(out[2]["tx_retries"], 0)

    def test_zero_sample_group_outputs_nan(self):
        with tempfile.NamedTemporaryFile("w", suffix=".csv", delete=False) as tf:
            tf.write("ts,a2dp,signal_dbm,tx_kbits,rx_kbits,tx_retries,tx_failed,beacon_loss,rx_drop_misc,wifi_event\n")
            tf.write("1.0,RUNNING,-50,72000,72000,10,0,0,0,\n")
            tf.write("3.0,RUNNING,-50,72000,72000,14,1,0,0,\n")
            path = tf.name
        try:
            argv_orig = sys.argv
            sys.argv = ["analyze-wifi-health.py", path]
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = mod.main()
            self.assertEqual(rc, 0)
            text = buf.getvalue()
            self.assertIn("| TX retries / s | 1.00 | nan |", text)
            self.assertFalse(math.isnan(1.0))
        finally:
            sys.argv = argv_orig
            pathlib.Path(path).unlink(missing_ok=True)


if __name__ == "__main__":
    unittest.main()
