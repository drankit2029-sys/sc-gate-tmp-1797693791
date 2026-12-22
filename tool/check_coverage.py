#!/usr/bin/env python3
"""Per-module line-coverage floors from an lcov report.

Why: CI only enforced one global line floor (75%) plus a one-line presence
check, so a risky module (backup/restore, erase-all, purchase, migration)
could lose most of its tests while the global number stayed green (r104
panel). Each module now has its own floor, set from the measured coverage
of the committed tree - a floor is a regression guard, not an aspiration.

Usage: flutter test --coverage && python3 tool/check_coverage.py
"""

import os
import sys

LCOV = "coverage/lcov.info"

# Module -> minimum line coverage in percent. lib/feature/<name>, lib/data,
# lib/core and lib/app are the modules. Set from the measured tree on
# 2026-12-22 (overall 88.50%, hand-written sources only) with ~1.5 points of
# slack: a module below its floor means tests were lost, not that the floor
# is high. Raise a floor when coverage rises; never lower one to pass.
FLOORS = {
    'lib/app': 73.0,
    'lib/core': 92.5,
    'lib/data': 81.0,
    'lib/feature/blocker': 86.0,
    'lib/feature/coach': 99.0,
    'lib/feature/common': 96.0,
    'lib/feature/dashboard': 88.0,
    'lib/feature/monetization': 70.5,
    'lib/feature/omr': 90.0,
    'lib/feature/practice': 85.5,
    'lib/feature/privacy': 94.5,
    'lib/feature/reminders': 87.0,
    'lib/feature/report': 90.0,
    'lib/feature/review': 86.0,
    'lib/feature/revision': 89.0,
    'lib/feature/settings': 91.0,
    'lib/feature/syllabus': 91.5,
    'lib/feature/vault': 84.0,
    'lib/main.dart': 54.0,
}

# The global floor: one implementation, one number (the inline CI copy was
# removed - r106 critic). Measured 88.50% on 2026-12-22; one point of slack.
GLOBAL_FLOOR = 87.0


def normalize(path):
    """lib-relative form of an lcov SF path (it may be absolute)."""
    marker = "/lib/"
    if marker in path:
        return "lib/" + path.split(marker, 1)[1]
    return path


def module_of(path):
    """The module a lib path belongs to, or None for excluded files."""
    if not path.startswith("lib/"):
        return None
    parts = path.split("/")
    if len(parts) < 2:
        return None
    if parts[1] == "feature":
        return "lib/feature/" + (parts[2] if len(parts) > 2 else "?")
    return "lib/" + parts[1]


def parse(path):
    found = {}
    hit = {}
    current = None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if line.startswith("SF:"):
                current = normalize(line[3:])
            elif line.startswith("LF:") and current:
                found[current] = int(line[3:])
            elif line.startswith("LH:") and current:
                hit[current] = int(line[3:])
    return found, hit


def main():
    if not os.path.exists(LCOV):
        print(f"missing {LCOV}: run `flutter test --coverage` first")
        return 1
    found, hit = parse(LCOV)
    per_module = {}
    for path, total in found.items():
        # Generated code is excluded, as CI's global floor does: it is
        # loaded by every DB test and would flatter every module.
        if path.endswith('.g.dart'):
            continue
        module = module_of(path)
        if module is None:
            continue
        entry = per_module.setdefault(module, [0, 0])
        entry[0] += total
        entry[1] += hit.get(path, 0)
    total_lines = sum(total for total, _ in per_module.values())
    total_hit = sum(ok for _, ok in per_module.values())
    overall = 100.0 * total_hit / total_lines if total_lines else 0.0
    failures = []
    # Every module in the report AND every module with a floor: a new feature
    # directory used to inherit no floor silently, and a removed one kept a
    # dead entry (r106 critic).
    for module in sorted(set(per_module) | set(FLOORS)):
        if module not in per_module:
            print(f"{module:32s} {'':>7s}  (no lines in the report) MISSING")
            failures.append(module)
            continue
        lines, covered = per_module[module]
        percent = 100.0 * covered / lines if lines else 0.0
        floor = FLOORS.get(module)
        mark = "ok"
        if floor is None:
            mark = "NO FLOOR"
            failures.append(module)
        elif percent < floor:
            mark = f"BELOW {floor}%"
            failures.append(module)
        print(f"{module:32s} {percent:6.2f}%  ({covered}/{lines}) {mark}")
    print(f"{'overall':32s} {overall:6.2f}%  ({total_hit}/{total_lines})")
    if overall < GLOBAL_FLOOR:
        print(f"overall coverage below the {GLOBAL_FLOOR}% global floor")
        return 1
    if failures:
        print("modules below their floor: " + ", ".join(failures))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
