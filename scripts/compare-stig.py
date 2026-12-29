#!/usr/bin/env python3
"""Compare current STIG scan results against a previous baseline.

Detects NEW findings (rules failing now that did not fail in the baseline) and
emits JSON, Markdown, and Harness-friendly env/output variables to drive a
conditional approval gate. Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import json
import shlex
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

XCCDF_NAMESPACES = (
    "http://checklists.nist.gov/xccdf/1.2",
    "http://checklists.nist.gov/xccdf/1.1",
)
RULE_PREFIX = "xccdf_org.ssgproject.content_rule_"
SEV_ORDER = {"high": 0, "medium": 1, "low": 2, "unknown": 3}
FAILING_RESULTS = {"fail", "error"}


def short_rule_id(rule_id: str) -> str:
    return rule_id[len(RULE_PREFIX) :] if rule_id.startswith(RULE_PREFIX) else rule_id


def load_findings_from_stigctl(path: Path, data: list) -> dict:
    """Raw `stigctl scan --format json` output: a list of rule results with vuln_id and status."""
    rules: dict[str, dict] = {}
    for r in data:
        if r.get("status") not in FAILING_RESULTS:
            continue
        vid = r["vuln_id"]
        rules[vid] = {
            "id": vid,
            "short_id": vid,
            "severity": (r.get("severity") or "unknown").lower(),
            "title": r.get("title") or vid,
            "refs": [r["rule_id"]] if r.get("rule_id") else [],
        }
    name = path.name
    flavor = name[: -len("-stigctl.json")] if name.endswith("-stigctl.json") else ""
    return {"flavor": flavor, "profile": "", "source": str(path), "failed_rules": rules}


def load_findings_from_json(path: Path) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(data, list):
        return load_findings_from_stigctl(path, data)
    rules: dict[str, dict] = {}
    for r in data.get("failed_rules", []):
        rid = r["id"]
        rules[rid] = {
            "id": rid,
            "short_id": r.get("short_id") or short_rule_id(rid),
            "severity": (r.get("severity") or "unknown").lower(),
            "title": r.get("title") or short_rule_id(rid),
            "refs": r.get("refs", []),
        }
    return {
        "flavor": data.get("flavor", ""),
        "profile": data.get("profile", ""),
        "source": str(path),
        "failed_rules": rules,
    }


def load_findings_from_xml(path: Path) -> dict:
    root = ET.parse(path).getroot()
    ns = None
    tr = None
    for uri in XCCDF_NAMESPACES:
        cand_ns = f"{{{uri}}}"
        cand_tr = root.find(f".//{cand_ns}TestResult")
        if cand_tr is not None:
            ns, tr = cand_ns, cand_tr
            break
    if ns is None or tr is None:
        raise SystemExit(f"ERROR: no XCCDF TestResult found in {path}")

    bench_rules = {
        r.attrib["id"]: r for r in root.findall(f".//{ns}Rule") if "id" in r.attrib
    }
    profile_el = tr.find(f"{ns}profile")
    profile = (
        profile_el.attrib.get("idref", "")
        if profile_el is not None
        else tr.attrib.get("id", "")
    )
    rules: dict[str, dict] = {}
    for rr in tr.findall(f"{ns}rule-result"):
        res = (rr.findtext(f"{ns}result") or "").strip().lower()
        if res not in FAILING_RESULTS:
            continue
        rid = rr.attrib.get("idref", "unknown")
        rule = bench_rules.get(rid)
        title_el = rule.find(f"{ns}title") if rule is not None else None
        title = (
            " ".join("".join(title_el.itertext()).split())
            if title_el is not None
            else short_rule_id(rid)
        )
        rules[rid] = {
            "id": rid,
            "short_id": short_rule_id(rid),
            "severity": (rr.attrib.get("severity") or "unknown").strip().lower(),
            "title": title,
            "refs": [],
        }
    return {
        "flavor": "",
        "profile": profile,
        "source": str(path),
        "failed_rules": rules,
    }


def load_findings(path: Path) -> dict:
    if path.suffix.lower() == ".json":
        return load_findings_from_json(path)
    return load_findings_from_xml(path)


def sort_rules(rules: list[dict]) -> list[dict]:
    return sorted(rules, key=lambda r: (SEV_ORDER.get(r["severity"], 9), r["short_id"]))


def find_baseline_file(baseline_dir: Path, flavor: str) -> Path | None:
    for name in (
        f"{flavor}-baseline.json",
        f"{flavor}-summary.json",
        f"{flavor}-stigctl.json",
        f"{flavor}-arf.xml",
        f"{flavor}-xccdf.xml",
    ):
        cand = baseline_dir / name
        if cand.is_file():
            return cand
    return None


def find_current_file(current_dir: Path, flavor: str) -> Path | None:
    for name in (
        f"{flavor}-summary.json",
        f"{flavor}-stigctl.json",
        f"{flavor}-arf.xml",
        f"{flavor}-xccdf.xml",
    ):
        cand = current_dir / name
        if cand.is_file():
            return cand
    return None


def discover_flavors(current_dir: Path) -> list[str]:
    flavors: set[str] = set()
    for suffix in ("-summary.json", "-stigctl.json", "-arf.xml", "-xccdf.xml"):
        for p in sorted(current_dir.glob(f"*{suffix}")):
            flavors.add(p.name[: -len(suffix)])
    return sorted(flavors)


def write_baselines(current_dir: Path, baseline_dir: Path, flavors: list[str]) -> int:
    baseline_dir.mkdir(parents=True, exist_ok=True)
    if not flavors:
        flavors = discover_flavors(current_dir)
    if not flavors:
        raise SystemExit(f"ERROR: no scan reports found in {current_dir}")
    for flavor in flavors:
        cur_path = find_current_file(current_dir, flavor)
        if cur_path is None:
            raise SystemExit(f"ERROR: no current scan report found for '{flavor}' in {current_dir}")
        cur = load_findings(cur_path)
        ordered = sort_rules(list(cur["failed_rules"].values()))
        # Deterministic, timestamp-free snapshot for clean git diffs
        payload = {
            "flavor": flavor,
            "profile": cur["profile"],
            "failed_count": len(ordered),
            "failed_rules": [
                {
                    "id": r["id"],
                    "short_id": r["short_id"],
                    "severity": r["severity"],
                    "title": r["title"],
                }
                for r in ordered
            ],
        }
        out = baseline_dir / f"{flavor}-baseline.json"
        out.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
        print(f"wrote baseline: {out} ({len(ordered)} known findings)")
    return 0


def compare_pair(
    flavor: str,
    current_path: Path,
    baseline_path: Path | None,
    allow_missing_baseline: bool,
) -> dict:
    cur = load_findings(current_path)
    cur_rules = cur["failed_rules"]

    if baseline_path is None:
        new_list = sort_rules(list(cur_rules.values()))
        return {
            "flavor": flavor,
            "profile": cur["profile"],
            "current_source": str(current_path),
            "baseline_source": None,
            "baseline_missing": True,
            "current_failed_count": len(cur_rules),
            "baseline_failed_count": 0,
            "new_failures_count": 0 if allow_missing_baseline else len(new_list),
            "resolved_failures_count": 0,
            "unchanged_failures_count": 0,
            "new_failures": [] if allow_missing_baseline else new_list,
            "resolved_failures": [],
        }

    base = load_findings(baseline_path)
    base_rules = base["failed_rules"]

    new_ids = set(cur_rules) - set(base_rules)
    resolved_ids = set(base_rules) - set(cur_rules)
    unchanged_ids = set(cur_rules) & set(base_rules)

    new_list = sort_rules([cur_rules[i] for i in new_ids])
    resolved_list = sort_rules([base_rules[i] for i in resolved_ids])

    return {
        "flavor": flavor,
        "profile": cur["profile"] or base["profile"],
        "current_source": str(current_path),
        "baseline_source": str(baseline_path),
        "baseline_missing": False,
        "current_failed_count": len(cur_rules),
        "baseline_failed_count": len(base_rules),
        "new_failures_count": len(new_list),
        "resolved_failures_count": len(resolved_list),
        "unchanged_failures_count": len(unchanged_ids),
        "new_failures": new_list,
        "resolved_failures": resolved_list,
    }


def render_markdown(report: dict) -> str:
    lines = ["# STIG Baseline Comparison", ""]
    status = "APPROVAL REQUIRED" if report["requires_approval"] else "PASS (no new findings)"
    lines.append(f"**Gate status:** {status}  ")
    lines.append(
        f"**New findings:** {report['new_findings_count']} | "
        f"**Resolved findings:** {report['resolved_findings_count']}"
    )
    lines.append("")
    lines.append("| Flavor | Baseline | Current | New | Resolved | Unchanged |")
    lines.append("|---|---:|---:|---:|---:|---:|")
    for fl in report["flavors"]:
        base_str = "(missing)" if fl["baseline_missing"] else str(fl["baseline_failed_count"])
        lines.append(
            f"| `{fl['flavor']}` | {base_str} | {fl['current_failed_count']} | "
            f"**{fl['new_failures_count']}** | {fl['resolved_failures_count']} | "
            f"{fl['unchanged_failures_count']} |"
        )
    lines.append("")

    for fl in report["flavors"]:
        if fl["new_failures"]:
            lines.append(f"## New Findings — `{fl['flavor']}`")
            if fl["baseline_missing"]:
                lines.append("_No previous baseline found; all current findings require review._")
            lines.append("")
            for r in fl["new_failures"]:
                lines.append(f"- **[{r['severity'].upper()}]** `{r['short_id']}` — {r['title']}")
            lines.append("")
        if fl["resolved_failures"]:
            lines.append(f"## Resolved Findings — `{fl['flavor']}`")
            lines.append("")
            for r in fl["resolved_failures"]:
                lines.append(f"- [{r['severity'].upper()}] `{r['short_id']}` — {r['title']}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def format_compact_list(report: dict, limit: int = 25) -> str:
    items: list[str] = []
    for fl in report["flavors"]:
        for r in fl["new_failures"]:
            items.append(f"{fl['flavor']}:[{r['severity']}]{r['short_id']}")
    if not items:
        return "none"
    if len(items) > limit:
        return ", ".join(items[:limit]) + f" (+{len(items) - limit} more)"
    return ", ".join(items)


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--baseline", type=Path, help="Single baseline file (summary.json, baseline.json, arf.xml)")
    p.add_argument("--current", type=Path, help="Single current scan file (summary.json, arf.xml)")
    p.add_argument("--flavor", default="", help="Flavor name for single-file comparison")
    p.add_argument("--baseline-dir", type=Path, help="Directory with previous baseline files")
    p.add_argument("--current-dir", type=Path, help="Directory with current scan reports")
    p.add_argument("--flavors", default="", help="Comma-separated list of flavors to compare (default: auto-discover)")
    p.add_argument("--write-baseline", action="store_true", help="Snapshot current reports into --baseline-dir and exit")
    p.add_argument("--allow-missing-baseline", action="store_true", help="Do not trigger approval gate if a flavor has no baseline yet")
    p.add_argument("--json-out", type=Path, help="Write JSON diff report")
    p.add_argument("--md-out", type=Path, help="Write Markdown diff report")
    p.add_argument("--env-out", type=Path, help="Write KEY=VALUE shell env file for CI output variables")
    p.add_argument("--no-fail", action="store_true", help="Exit 0 even when new findings require approval (let downstream CI gate block)")
    args = p.parse_args(argv)

    flavors = [f.strip() for f in args.flavors.split(",") if f.strip()]

    if args.write_baseline:
        if not args.current_dir or not args.baseline_dir:
            raise SystemExit("ERROR: --write-baseline requires --current-dir and --baseline-dir")
        return write_baselines(args.current_dir, args.baseline_dir, flavors)

    results: list[dict] = []
    if args.current:
        flavor = args.flavor or args.current.name.split("-")[0]
        base_path = args.baseline if args.baseline and args.baseline.is_file() else None
        results.append(compare_pair(flavor, args.current, base_path, args.allow_missing_baseline))
    elif args.current_dir:
        if not flavors:
            flavors = discover_flavors(args.current_dir)
        if not flavors:
            raise SystemExit(f"ERROR: no scan reports found in {args.current_dir}")
        for flavor in flavors:
            cur_path = find_current_file(args.current_dir, flavor)
            if cur_path is None:
                raise SystemExit(f"ERROR: missing current scan report for '{flavor}' in {args.current_dir}")
            base_path = find_baseline_file(args.baseline_dir, flavor) if args.baseline_dir else None
            results.append(compare_pair(flavor, cur_path, base_path, args.allow_missing_baseline))
    else:
        raise SystemExit("ERROR: provide either --current or --current-dir")

    total_new = sum(r["new_failures_count"] for r in results)
    total_resolved = sum(r["resolved_failures_count"] for r in results)
    requires_approval = total_new > 0

    report = {
        "requires_approval": requires_approval,
        "new_findings_count": total_new,
        "resolved_findings_count": total_resolved,
        "flavors": results,
    }
    md = render_markdown(report)
    compact = format_compact_list(report)

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if args.md_out:
        args.md_out.parent.mkdir(parents=True, exist_ok=True)
        args.md_out.write_text(md, encoding="utf-8")
    if args.env_out:
        args.env_out.parent.mkdir(parents=True, exist_ok=True)
        env_lines = [
            f"STIG_APPROVAL_REQUIRED={'true' if requires_approval else 'false'}",
            f"STIG_NEW_FINDINGS_COUNT={total_new}",
            f"STIG_RESOLVED_FINDINGS_COUNT={total_resolved}",
            f"STIG_NEW_FINDINGS_LIST={shlex.quote(compact)}",
        ]
        args.env_out.write_text("\n".join(env_lines) + "\n", encoding="utf-8")

    print(md, end="")

    if requires_approval and not args.no_fail:
        return 3
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
