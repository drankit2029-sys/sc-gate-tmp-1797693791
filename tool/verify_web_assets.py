#!/usr/bin/env python3
"""Verifies the committed Drift web binaries against web/DRIFT_ASSETS_VERSION.

The version line must match the locked drift release, and each recorded
sha256 must match the committed file: a binary from another release (or a
damaged one) passes the version check but fails only at runtime in a browser
(r96 panel). Stdlib only, like the other tool/ scripts, so CI needs no Dart.
"""

import hashlib
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RECORD = ROOT / 'web' / 'DRIFT_ASSETS_VERSION'
LOCK = ROOT / 'pubspec.lock'
ASSETS = ['sqlite3.wasm', 'drift_worker.dart.js']


def locked_drift_version(lock_text: str) -> str | None:
    match = re.search(
        r'^  drift:\n(?:.*\n)*?    version: "([^"]+)"', lock_text, re.MULTILINE
    )
    return match.group(1) if match else None


def main() -> int:
    lines = RECORD.read_text().splitlines()
    version = lines[0].strip() if lines else ''
    locked = locked_drift_version(LOCK.read_text())
    if locked is None:
        print('FAIL: drift is not in pubspec.lock')
        return 1
    if version != locked:
        print(f'FAIL: web assets are from drift {version}, lock has {locked}')
        return 1
    recorded = {}
    for line in lines[1:]:
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        name, _, digest = line.partition(' ')
        recorded[name] = digest
    failed = False
    for asset in ASSETS:
        path = ROOT / 'web' / asset
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if recorded.get(asset) != digest:
            print(f'FAIL: {asset} sha256 {digest} != recorded {recorded.get(asset)}')
            failed = True
    if not failed:
        print(f'OK: web assets match drift {version}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
