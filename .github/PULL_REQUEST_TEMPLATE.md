## What changed

## Verification
- [ ] `shellcheck scripts/*.sh scripts/bt-afh-guard tests/run.sh` passes at default severity
- [ ] `bash tests/run.sh` passes
- [ ] Kernel patches pass `checkpatch.pl --strict --no-tree` and `git am` (if modified)
- [ ] No proprietary firmware blobs or unscrubbed PII (MACs/SSIDs/hostnames/LAN IPs) included
- [ ] Tested on hardware (state laptop model, kernel, and WL firmware), or marked untested
