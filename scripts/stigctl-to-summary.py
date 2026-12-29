#!/usr/bin/env python3
"""Normalise `stigctl scan --format json` output into <flavor>-summary.json (standard library only)."""

from __future__ import annotations

import argparse
import json
from collections import Counter
from pathlib import Path

SEV_ORDER = {"high": 0, "medium": 1, "low": 2, "unknown": 3}
STATUSES = ("pass", "fail", "exception", "not_applicable", "manual", "skipped", "error")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("stigctl_json", type=Path)
    ap.add_argument("--summary-json", type=Path, required=True)
    ap.add_argument("--flavor", required=True)
    ap.add_argument("--image", default="")
    ap.add_argument("--profile", default="")
    ap.add_argument("--baseline", default="rhel10:v1r3")
    args = ap.parse_args()

    results = json.loads(args.stigctl_json.read_text(encoding="utf-8"))
    counts = Counter(r.get("status", "error") for r in results)
    failed = [r for r in results if r.get("status") in ("fail", "error")]
    failed.sort(key=lambda r: (SEV_ORDER.get((r.get("severity") or "unknown").lower(), 9), r["vuln_id"]))
    by_sev = Counter((r.get("severity") or "unknown").lower() for r in failed)

    summary = {
        "engine": "stigctl",
        "baseline": args.baseline,
        "flavor": args.flavor,
        "profile": args.profile,
        "image": args.image,
        "counts": {s: counts.get(s, 0) for s in STATUSES},
        "failed_by_severity": dict(sorted(by_sev.items(), key=lambda kv: SEV_ORDER.get(kv[0], 9))),
        "failed_rules": [
            {
                "id": r["vuln_id"],
                "short_id": r["vuln_id"],
                "rule_id": r.get("rule_id", ""),
                "severity": (r.get("severity") or "unknown").lower(),
                "title": r.get("title", ""),
            }
            for r in failed
        ],
    }
    args.summary_json.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
