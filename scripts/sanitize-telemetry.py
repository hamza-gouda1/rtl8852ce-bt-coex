#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""sanitize-telemetry.py — deterministic PII scrubber for telemetry outputs.

Redacts MAC/BSSID addresses, hostnames, Wi-Fi SSIDs, and RFC1918/campus IPv4
addresses across .txt, .log, .csv, and .gz capture files while preserving
firmware versions, hex masks, timestamps, and numeric measurements. stdlib only.
"""

import argparse
import gzip
import io
import os
import re
import socket
import sys

MAC_RE = re.compile(r"\b(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}\b")
PRIVATE_IP_RE = re.compile(
    r"\b(?:10\.(?:\d{1,3}\.){2}\d{1,3}"
    r"|192\.168\.\d{1,3}\.\d{1,3}"
    r"|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b"
)
IW_SSID_COLON_RE = re.compile(r"(^\s*SSID:\s+)(.+?)\s*$", re.MULTILINE)
IW_SSID_SPACE_RE = re.compile(r"(^\s*ssid\s+)(.+?)\s*$", re.MULTILINE)
SUMMARY_SSID_RE = re.compile(r"(\bssid=)(\S+(?:\s+[A-Z][A-Za-z0-9_-]+)*)(?=\s+ps0=|\s*$)")
SUPP_SSID_RE = re.compile(r"(\bSSID=')([^']+)(')")
JOURNAL_HOST_RE = re.compile(
    r"^([A-Z][a-z]{2}\s+\d+\s+\d{2}:\d{2}:\d{2}\s+|"
    r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[^\s]*\s+)([A-Za-z0-9._-]+)(\s+(?:kernel|bt-afh-guard|wpa_supplicant|NetworkManager|systemd|sudo)\b)",
    re.MULTILINE,
)

PRESERVED_MACS = {"00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff"}
PRESERVED_SSIDS = {
    "ap-redacted",
    "campus-AP",
    "campus-ap",
    "phone-hotspot",
    "home-ap-2g",
    "cafe-ap-2g",
}
KNOWN_SSID_MAP = {
    "Hamza Gouda": "phone-hotspot",
    "MSA-Student": "campus-AP",
    "Gouda iModem": "home-ap-2g",
    "Beanos": "cafe-ap-2g",
}
KNOWN_HOSTNAMES = (
    "hamza-gouda-ASUS-TUF-Gaming-F16-FX608JHR-FX608JHR",
)


def _replace_mac(match):
    val = match.group(0)
    low = val.lower()
    if low in PRESERVED_MACS or low.startswith("02:00:00:00:00:"):
        return val
    return "xx:xx:xx:xx:xx:xx"


def _make_ip_replacer(ip_map):
    def _replace_ip(match):
        ip = match.group(0)
        if ip not in ip_map:
            idx = len(ip_map) + 1
            if idx <= 254:
                ip_map[ip] = f"192.0.2.{idx}"
            else:
                ip_map[ip] = f"198.51.100.{((idx - 255) % 254) + 1}"
        return ip_map[ip]

    return _replace_ip


def scrub_text(text, extra_ssids=(), extra_hosts=()):
    """Return scrubbed text with PII replaced deterministically."""
    ip_map = {}

    for raw, mapped in KNOWN_SSID_MAP.items():
        text = text.replace(raw, mapped)
    for ssid in extra_ssids:
        if ssid and ssid not in PRESERVED_SSIDS:
            text = text.replace(ssid, "ap-redacted")

    hosts = set(KNOWN_HOSTNAMES) | set(extra_hosts)
    cur_host = socket.gethostname()
    if cur_host and cur_host not in ("localhost", "linux-host"):
        hosts.add(cur_host)
    for host in sorted(hosts, key=len, reverse=True):
        if host:
            text = text.replace(host, "linux-host")

    text = JOURNAL_HOST_RE.sub(r"\1linux-host\3", text)
    text = MAC_RE.sub(_replace_mac, text)
    text = PRIVATE_IP_RE.sub(_make_ip_replacer(ip_map), text)

    def _ssid_sub(match):
        prefix, val = match.group(1), match.group(2)
        if val in PRESERVED_SSIDS:
            return match.group(0)
        return f"{prefix}{KNOWN_SSID_MAP.get(val, 'ap-redacted')}"

    text = IW_SSID_COLON_RE.sub(_ssid_sub, text)
    text = IW_SSID_SPACE_RE.sub(_ssid_sub, text)
    text = SUMMARY_SSID_RE.sub(_ssid_sub, text)
    text = SUPP_SSID_RE.sub(
        lambda m: m.group(0) if m.group(2) in PRESERVED_SSIDS else f"{m.group(1)}ap-redacted{m.group(3)}",
        text,
    )
    return text


def scrub_file(path, extra_ssids=(), extra_hosts=()):
    """Scrub a single .txt/.log/.csv/.md or .gz file in place; return True if modified."""
    is_gz = path.endswith(".gz")
    if is_gz:
        with gzip.open(path, "rt", encoding="utf-8", errors="replace") as fh:
            orig = fh.read()
    else:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            orig = fh.read()

    cleaned = scrub_text(orig, extra_ssids=extra_ssids, extra_hosts=extra_hosts)
    if cleaned == orig:
        return False

    if is_gz:
        with gzip.GzipFile(path, "wb", mtime=0) as gzf:
            with io.TextIOWrapper(gzf, encoding="utf-8") as fh:
                fh.write(cleaned)
    else:
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(cleaned)
    return True


def iter_target_files(paths):
    """Yield scrubbable files from file or directory paths."""
    exts = (".txt", ".log", ".csv", ".txt.gz", ".log.gz", ".csv.gz")
    for p in paths:
        if os.path.isfile(p):
            yield p
        elif os.path.isdir(p):
            for root, _, files in sorted(os.walk(p)):
                for name in sorted(files):
                    if name.endswith(exts):
                        yield os.path.join(root, name)


def main():
    ap = argparse.ArgumentParser(
        description="Deterministically scrub MACs, BSSIDs, SSIDs, hostnames, and RFC1918 IPs from telemetry files."
    )
    ap.add_argument("paths", nargs="+", help="Files or directories to scrub")
    ap.add_argument(
        "--in-place",
        action="store_true",
        help="Modify target files in place (required when passing directories)",
    )
    ap.add_argument(
        "--redact-ssid",
        action="append",
        default=[],
        help="Additional literal SSID string to redact",
    )
    ap.add_argument(
        "--redact-host",
        action="append",
        default=[],
        help="Additional literal hostname to redact",
    )
    args = ap.parse_args()

    if not args.in_place:
        if len(args.paths) != 1 or not os.path.isfile(args.paths[0]):
            print("error: pass --in-place when scrubbing directories or multiple files", file=sys.stderr)
            return 2
        with open(args.paths[0], "r", encoding="utf-8", errors="replace") as fh:
            sys.stdout.write(
                scrub_text(fh.read(), extra_ssids=args.redact_ssid, extra_hosts=args.redact_host)
            )
        return 0

    changed = 0
    total = 0
    for fpath in iter_target_files(args.paths):
        total += 1
        if scrub_file(fpath, extra_ssids=args.redact_ssid, extra_hosts=args.redact_host):
            changed += 1
    print(f"sanitize-telemetry: checked {total} files, updated {changed}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
