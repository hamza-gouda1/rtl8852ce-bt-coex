Phase-1 baseline (600 s, 37,149 ACL frames, Wi-Fi idle-ish):
  stalls>50ms: 488 | starved: 74.0 s | worst: 541.9 ms
  (aggregated metrics in docs/MEASUREMENTS.md; raw Phase-1 HCI trace not archived)
  coex_state-121snapshots.log.gz   121 btc_info snapshots on 5 s cadence
  traffic-phase1.log               interface byte/packet samples during Phase 1

Association-cliff & guard-active captures (docs/MEASUREMENTS.md):
  association-cliff-*.txt          2.4 GHz ch 4 A/B/A ACL TX captures (cafe-ap-2g)
  guard-active-20261121-acl.txt.gz 600 s guard-active AAC capture (23,142 ACL TX
                                   packets, 1,099 stalls > 50 ms)

2026-11-21/23 firmware-coexistence investigation (docs/ROOT-CAUSE.md,
docs/MEASUREMENTS.md). MAC addresses, SSIDs, hostnames, and RFC1918/campus
IPs are scrubbed; kernel logs are gzipped. A NOTE.txt in a run folder
records what that run establishes and its limits.
  coex-aba-YYYYMMDD-HHMMSS/        scripts/coex-aba.sh runs: summary.txt,
                                   per-window folders (acl.txt, btc_info
                                   before/after, ping, guard journal, kernel log;
                                   -l runs also record load.log and link events)
  btc-h2c-ack-YYYYMMDD-HHMMSS/     scripts/btc-h2c-ack-probe.sh runs: firmware
                                   done-ack codes for SET_CX_POLICY per step,
                                   btc_info per step, kernel log
  btc-slot-probe-YYYYMMDD-HHMMSS/  scripts/btc-slot-probe.sh runs: slot-table
                                   TLV accept/refuse sweep and SET_SLOT_TABLE acks
  btc-slot-ab-YYYYMMDD-HHMMSS/     scripts/btc-slot-ab.sh runs: slot field-order A/B
  link-soak-YYYYMMDD-HHMMSS/       scripts/link-soak.sh runs: steady-link policy soaks
