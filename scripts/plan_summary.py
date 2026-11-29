#!/usr/bin/env python3
"""Sanitized Terraform plan summary for public CI output (F-01).

Reads the JSON form of a saved plan (``terraform show -json tfplan``) and prints
only counts: how many resources will be created, updated, replaced or destroyed,
broken down by resource *type*. It never prints resource names, attribute
values, ARNs, account IDs or outputs, so the result is safe for a public
repository's job summary. The full plan stays in the private, encrypted
artifact bucket.

Usage:
    terraform show -json tfplan | python3 scripts/plan_summary.py
    python3 scripts/plan_summary.py plan.json
"""

from __future__ import annotations

import json
import sys
from collections import Counter
from typing import Any

ACTIONS = ("create", "update", "replace", "delete")


def classify(actions: list[str]) -> str | None:
    if actions in (["no-op"], ["read"]):
        return None
    if "create" in actions and "delete" in actions:
        return "replace"
    if actions == ["create"]:
        return "create"
    if actions == ["update"]:
        return "update"
    if actions == ["delete"]:
        return "delete"
    return None


def summarize(plan: dict[str, Any]) -> dict[str, Any]:
    totals: Counter[str] = Counter()
    by_type: dict[str, Counter[str]] = {}
    for change in plan.get("resource_changes", []):
        if change.get("mode") != "managed":
            continue
        kind = classify(change.get("change", {}).get("actions", []))
        if kind is None:
            continue
        totals[kind] += 1
        by_type.setdefault(change["type"], Counter())[kind] += 1
    return {"totals": {a: totals.get(a, 0) for a in ACTIONS}, "by_type": by_type}


def to_markdown(summary: dict[str, Any], title: str = "Terraform plan (sanitized)") -> str:
    t = summary["totals"]
    lines = [
        f"## {title}",
        "",
        f"**{t['create']} to add, {t['update']} to change, {t['replace']} to replace, {t['delete']} to destroy.**",
        "",
    ]
    if summary["by_type"]:
        lines += ["| Resource type | Add | Change | Replace | Destroy |", "|---|---:|---:|---:|---:|"]
        for rtype in sorted(summary["by_type"]):
            c = summary["by_type"][rtype]
            lines.append(f"| `{rtype}` | {c['create']} | {c['update']} | {c['replace']} | {c['delete']} |")
    else:
        lines.append("No changes.")
    lines += ["", "Resource names and values are omitted; the full plan is stored in the private artifact bucket."]
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        with open(argv[1]) as fh:
            raw = fh.read()
    else:
        raw = sys.stdin.read()
    print(to_markdown(summarize(json.loads(raw))))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
