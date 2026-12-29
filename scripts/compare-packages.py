#!/usr/bin/env python3
"""Compare current RPM package manifests against a previous baseline.

Detects added, removed, and version-changed packages (including multi-version
entries such as kernel or gpg-pubkey) and emits JSON, Markdown, and Harness-
friendly env/output variables to drive a conditional approval gate (and future
Jira change ticket creation). Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import json
import shlex
import sys
from collections import defaultdict
from pathlib import Path


def pkg_key(p: dict) -> str:
    return f"{p['name']}.{p['arch']}" if p.get("arch") else p["name"]


def load_manifest(path: Path) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))
    by_key: dict[str, set[str]] = defaultdict(set)
    for p in data.get("packages", []):
        evr = p.get("evr")
        if not evr:
            ep = str(p.get("epoch") or "0")
            evr = f"{p['version']}-{p['release']}" if ep == "0" else f"{ep}:{p['version']}-{p['release']}"
        by_key[pkg_key(p)].add(evr)
    return {
        "flavor": data.get("flavor", ""),
        "source": str(path),
        "package_count": sum(len(v) for v in by_key.values()),
        "packages": {k: sorted(v) for k, v in sorted(by_key.items())},
        "raw_packages": data.get("packages", []),
    }


def find_manifest(directory: Path, flavor: str, names: tuple[str, ...]) -> Path | None:
    for tpl in names:
        cand = directory / tpl.format(flavor=flavor)
        if cand.is_file():
            return cand
    return None


def discover_flavors(current_dir: Path) -> list[str]:
    flavors: set[str] = set()
    for p in sorted(current_dir.glob("*-packages.json")):
        flavors.add(p.name[: -len("-packages.json")])
    return sorted(flavors)


def write_baselines(current_dir: Path, baseline_dir: Path, flavors: list[str]) -> int:
    baseline_dir.mkdir(parents=True, exist_ok=True)
    if not flavors:
        flavors = discover_flavors(current_dir)
    if not flavors:
        raise SystemExit(f"ERROR: no *-packages.json manifests found in {current_dir}")
    for flavor in flavors:
        cur_path = find_manifest(current_dir, flavor, ("{flavor}-packages.json",))
        if cur_path is None:
            raise SystemExit(f"ERROR: missing {flavor}-packages.json in {current_dir}")
        cur = load_manifest(cur_path)
        ordered = sorted(
            cur["raw_packages"],
            key=lambda p: (p["name"], p.get("arch", ""), str(p.get("epoch", "0")), p["version"], p["release"]),
        )
        # Deterministic, image-tag-free baseline for clean git diffs
        payload = {
            "flavor": flavor,
            "package_count": len(ordered),
            "packages": [
                {
                    "name": p["name"],
                    "epoch": str(p.get("epoch", "0")),
                    "version": p["version"],
                    "release": p["release"],
                    "arch": p.get("arch", ""),
                    "evr": p["evr"],
                }
                for p in ordered
            ],
        }
        out = baseline_dir / f"{flavor}-packages-baseline.json"
        out.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
        print(f"wrote package baseline: {out} ({len(ordered)} packages)")
    return 0


def compare_pair(
    flavor: str,
    current_path: Path,
    baseline_path: Path | None,
    allow_missing_baseline: bool,
) -> dict:
    cur = load_manifest(current_path)
    cur_pkgs = cur["packages"]

    if baseline_path is None:
        added = [
            {"package": k, "to": ", ".join(evrs)}
            for k, evrs in sorted(cur_pkgs.items())
        ]
        return {
            "flavor": flavor,
            "current_source": str(current_path),
            "baseline_source": None,
            "baseline_missing": True,
            "baseline_count": 0,
            "current_count": cur["package_count"],
            "added_count": 0 if allow_missing_baseline else len(added),
            "removed_count": 0,
            "changed_count": 0,
            "unchanged_count": 0,
            "total_changes": 0 if allow_missing_baseline else len(added),
            "added": [] if allow_missing_baseline else added,
            "removed": [],
            "changed": [],
        }

    base = load_manifest(baseline_path)
    base_pkgs = base["packages"]

    added: list[dict] = []
    removed: list[dict] = []
    changed: list[dict] = []
    unchanged = 0

    for k in sorted(set(cur_pkgs) | set(base_pkgs)):
        in_base = k in base_pkgs
        in_cur = k in cur_pkgs
        if in_cur and not in_base:
            added.append({"package": k, "to": ", ".join(cur_pkgs[k])})
        elif in_base and not in_cur:
            removed.append({"package": k, "from": ", ".join(base_pkgs[k])})
        elif base_pkgs[k] != cur_pkgs[k]:
            # For multi-version packages (e.g. gpg-pubkey, kernel), classify pure additions/removals cleanly
            b_only = sorted(set(base_pkgs[k]) - set(cur_pkgs[k]))
            c_only = sorted(set(cur_pkgs[k]) - set(base_pkgs[k]))
            if c_only and not b_only:
                added.append({"package": k, "to": ", ".join(c_only)})
            elif b_only and not c_only:
                removed.append({"package": k, "from": ", ".join(b_only)})
            else:
                changed.append({"package": k, "from": ", ".join(b_only), "to": ", ".join(c_only)})
        else:
            unchanged += len(cur_pkgs[k])

    total = len(added) + len(removed) + len(changed)
    return {
        "flavor": flavor,
        "current_source": str(current_path),
        "baseline_source": str(baseline_path),
        "baseline_missing": False,
        "baseline_count": base["package_count"],
        "current_count": cur["package_count"],
        "added_count": len(added),
        "removed_count": len(removed),
        "changed_count": len(changed),
        "unchanged_count": unchanged,
        "total_changes": total,
        "added": added,
        "removed": removed,
        "changed": changed,
    }


def render_markdown(report: dict, max_per_section: int = 50) -> str:
    lines = ["# RPM Package Baseline Comparison", ""]
    status = "APPROVAL REQUIRED" if report["requires_approval"] else "PASS (no package changes)"
    lines.append(f"**Gate status:** {status}  ")
    lines.append(
        f"**Total changes:** {report['total_changes']} "
        f"(+{report['added_count']} added, -{report['removed_count']} removed, "
        f"~{report['changed_count']} changed)"
    )
    lines.append("")
    lines.append("| Flavor | Baseline | Current | Added | Removed | Changed |")
    lines.append("|---|---:|---:|---:|---:|---:|")
    for fl in report["flavors"]:
        base_str = "(missing)" if fl["baseline_missing"] else str(fl["baseline_count"])
        lines.append(
            f"| `{fl['flavor']}` | {base_str} | {fl['current_count']} | "
            f"**{fl['added_count']}** | **{fl['removed_count']}** | **{fl['changed_count']}** |"
        )
    lines.append("")

    for fl in report["flavors"]:
        if fl["total_changes"] == 0:
            continue
        lines.append(f"## Package Changes — `{fl['flavor']}`")
        if fl["baseline_missing"]:
            lines.append("_No previous package baseline found; full manifest requires review._")
        lines.append("")
        if fl["added"]:
            lines.append(f"### Added ({fl['added_count']})")
            for item in fl["added"][:max_per_section]:
                lines.append(f"- `+` `{item['package']}` `{item['to']}`")
            if fl["added_count"] > max_per_section:
                lines.append(f"- _...and {fl['added_count'] - max_per_section} more_")
            lines.append("")
        if fl["removed"]:
            lines.append(f"### Removed ({fl['removed_count']})")
            for item in fl["removed"][:max_per_section]:
                lines.append(f"- `-` `{item['package']}` `{item['from']}`")
            if fl["removed_count"] > max_per_section:
                lines.append(f"- _...and {fl['removed_count'] - max_per_section} more_")
            lines.append("")
        if fl["changed"]:
            lines.append(f"### Changed ({fl['changed_count']})")
            for item in fl["changed"][:max_per_section]:
                lines.append(f"- `~` `{item['package']}` `{item['from']}` -> `{item['to']}`")
            if fl["changed_count"] > max_per_section:
                lines.append(f"- _...and {fl['changed_count'] - max_per_section} more_")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def format_compact_summary(report: dict, limit: int = 25) -> str:
    items: list[str] = []
    for fl in report["flavors"]:
        for item in fl["added"]:
            items.append(f"{fl['flavor']}:+{item['package']}={item['to']}")
        for item in fl["removed"]:
            items.append(f"{fl['flavor']}:-{item['package']}={item['from']}")
        for item in fl["changed"]:
            items.append(f"{fl['flavor']}:~{item['package']}:{item['from']}->{item['to']}")
    if not items:
        return "none"
    if len(items) > limit:
        return ", ".join(items[:limit]) + f" (+{len(items) - limit} more)"
    return ", ".join(items)


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--baseline", type=Path, help="Single baseline manifest JSON")
    p.add_argument("--current", type=Path, help="Single current manifest JSON")
    p.add_argument("--flavor", default="", help="Flavor name for single-file comparison")
    p.add_argument("--baseline-dir", type=Path, help="Directory with previous package baseline files")
    p.add_argument("--current-dir", type=Path, help="Directory with current *-packages.json manifests")
    p.add_argument("--flavors", default="", help="Comma-separated list of flavors (default: auto-discover)")
    p.add_argument("--write-baseline", action="store_true", help="Snapshot current manifests into --baseline-dir")
    p.add_argument("--allow-missing-baseline", action="store_true", help="Do not trigger approval gate if baseline is missing")
    p.add_argument("--json-out", type=Path, help="Write JSON diff report")
    p.add_argument("--md-out", type=Path, help="Write Markdown diff report")
    p.add_argument("--env-out", type=Path, help="Write KEY=VALUE shell env file for CI output variables")
    p.add_argument("--no-fail", action="store_true", help="Exit 0 even when changes require approval")
    args = p.parse_args(argv)

    flavors = [f.strip() for f in args.flavors.split(",") if f.strip()]

    if args.write_baseline:
        if not args.current_dir or not args.baseline_dir:
            raise SystemExit("ERROR: --write-baseline requires --current-dir and --baseline-dir")
        return write_baselines(args.current_dir, args.baseline_dir, flavors)

    results: list[dict] = []
    if args.current:
        flavor = args.flavor or args.current.name.replace("-packages.json", "")
        base_path = args.baseline if args.baseline and args.baseline.is_file() else None
        results.append(compare_pair(flavor, args.current, base_path, args.allow_missing_baseline))
    elif args.current_dir:
        if not flavors:
            flavors = discover_flavors(args.current_dir)
        if not flavors:
            raise SystemExit(f"ERROR: no *-packages.json manifests found in {args.current_dir}")
        for flavor in flavors:
            cur_path = find_manifest(args.current_dir, flavor, ("{flavor}-packages.json",))
            if cur_path is None:
                raise SystemExit(f"ERROR: missing {flavor}-packages.json in {args.current_dir}")
            base_path = (
                find_manifest(
                    args.baseline_dir,
                    flavor,
                    ("{flavor}-packages-baseline.json", "{flavor}-packages.json"),
                )
                if args.baseline_dir
                else None
            )
            results.append(compare_pair(flavor, cur_path, base_path, args.allow_missing_baseline))
    else:
        raise SystemExit("ERROR: provide either --current or --current-dir")

    added_total = sum(r["added_count"] for r in results)
    removed_total = sum(r["removed_count"] for r in results)
    changed_total = sum(r["changed_count"] for r in results)
    total_changes = sum(r["total_changes"] for r in results)
    requires_approval = total_changes > 0

    report = {
        "requires_approval": requires_approval,
        "total_changes": total_changes,
        "added_count": added_total,
        "removed_count": removed_total,
        "changed_count": changed_total,
        "flavors": results,
    }
    md = render_markdown(report)
    compact = format_compact_summary(report)

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if args.md_out:
        args.md_out.parent.mkdir(parents=True, exist_ok=True)
        args.md_out.write_text(md, encoding="utf-8")
    if args.env_out:
        args.env_out.parent.mkdir(parents=True, exist_ok=True)
        env_lines = [
            f"PKG_APPROVAL_REQUIRED={'true' if requires_approval else 'false'}",
            f"PKG_CHANGES_COUNT={total_changes}",
            f"PKG_ADDED_COUNT={added_total}",
            f"PKG_REMOVED_COUNT={removed_total}",
            f"PKG_CHANGED_COUNT={changed_total}",
            f"PKG_CHANGES_SUMMARY={shlex.quote(compact)}",
        ]
        args.env_out.write_text("\n".join(env_lines) + "\n", encoding="utf-8")

    print(md, end="")

    if requires_approval and not args.no_fail:
        return 3
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
