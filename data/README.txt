Phase-1 stall analysis (600 s, 37149 ACL frames):
  stalls>50ms: 488 | starved: 74.0 s | worst: 541.9 ms
  distribution: see MEASUREMENTS.md; policy A/B: policy-test-003640 phases

2026-11-21/22 firmware-handshake investigation (docs/MEASUREMENTS.md,
"Why time-division never ran"). MAC addresses are masked as
xx:xx:xx:xx:xx:xx; kernel logs are gzipped. A NOTE.txt in a run folder
says what that run can and cannot be used for.
  coex-aba-YYYYMMDD-HHMMSS/   scripts/coex-aba.sh runs: summary.txt, one
                              folder per window (acl.txt capture, btc_info
                              before/after, ping, guard journal, kernel log)
  btc-h2c-ack-YYYYMMDD-HHMMSS/ scripts/btc-h2c-ack-probe.sh runs: firmware
                              done-ack codes for SET_CX_POLICY per step,
                              btc_info per step, kernel log
