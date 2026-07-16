#!/usr/bin/env python3
"""Summarise bench/results/ into a markdown table for the README.

Reads the artifacts produced by scripts/bench-install.sh, bench-read.sh,
and bench-write.sh under bench/results/mode-<mode>/{install,read,write}/
across N iterations, computes the median per (mode, workload,
concurrency), and prints a markdown table.

No pip dependencies — stdlib only.
"""
from __future__ import annotations

import json
import re
import statistics
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
RESULTS = HERE / "bench" / "results"


def _median(values: list[float]) -> float | None:
    if not values:
        return None
    return statistics.median(values)


def _kv_file(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def summarise_install(mode_dir: Path) -> list[float]:
    d = mode_dir / "install"
    if not d.exists():
        return []
    return [
        float(_kv_file(f)["wall_ms"])
        for f in sorted(d.glob("iter-*.txt"))
        if "wall_ms" in _kv_file(f)
    ]


def summarise_read(mode_dir: Path) -> dict[int, dict[str, float | int]]:
    d = mode_dir / "read"
    if not d.exists():
        return {}
    per_c: dict[int, dict[str, list[float]]] = {}
    for f in sorted(d.glob("iter-*-c*.json")):
        m = re.search(r"c(\d+)\.json$", f.name)
        if not m:
            continue
        c = int(m.group(1))
        try:
            data = json.loads(f.read_text())
        except Exception:
            continue
        # oha 1.x JSON: summary.requestsPerSec, summary.successRate,
        # latencyPercentiles.p50/p99 in seconds.
        summary = data.get("summary", {})
        rps = summary.get("requestsPerSec")
        p50_s = data.get("latencyPercentiles", {}).get("p50")
        p99_s = data.get("latencyPercentiles", {}).get("p99")
        p50 = p50_s * 1000 if p50_s is not None else None
        p99 = p99_s * 1000 if p99_s is not None else None
        ok_pct = summary.get("successRate", 0) * 100 if "successRate" in summary else None
        entry = per_c.setdefault(c, {"rps": [], "p50": [], "p99": [], "ok_pct": []})
        if rps is not None:
            entry["rps"].append(rps)
        if p50 is not None:
            entry["p50"].append(p50)
        if p99 is not None:
            entry["p99"].append(p99)
        if ok_pct is not None:
            entry["ok_pct"].append(ok_pct)
    return {
        c: {k: _median(v) for k, v in entries.items()}  # type: ignore[misc]
        for c, entries in per_c.items()
    }


def summarise_write(mode_dir: Path) -> dict[int, dict[str, float | int]]:
    d = mode_dir / "write"
    if not d.exists():
        return {}
    per_c: dict[int, dict[str, list[float]]] = {}
    for f in sorted(d.glob("iter-*-c*.txt")):
        kv = _kv_file(f)
        try:
            c = int(kv.get("concurrency", "-1"))
            rps = float(kv.get("write_rps", "0"))
            catchup = float(kv.get("replica_catchup_ms", "-1"))
            visible = int(kv.get("visible_on_replica", "0"))
            total = int(kv.get("total_posts", "0"))
        except ValueError:
            continue
        e = per_c.setdefault(c, {"rps": [], "catchup_ms": [], "vis_pct": []})
        e["rps"].append(rps)
        if catchup >= 0:
            e["catchup_ms"].append(catchup)
        if total > 0:
            e["vis_pct"].append(100.0 * visible / total)
    return {c: {k: _median(v) for k, v in e.items()} for c, e in per_c.items()}  # type: ignore[misc]


def fmt(v):
    if v is None:
        return "-"
    if isinstance(v, float):
        if v >= 100:
            return f"{v:.0f}"
        return f"{v:.1f}"
    return str(v)


def main() -> None:
    if not RESULTS.exists():
        print("no results yet")
        return
    modes = sorted(p.name.removeprefix("mode-") for p in RESULTS.glob("mode-*"))

    print("## Install-time (wall clock, median of N iterations)\n")
    print("| Mode | Install wall (ms) |")
    print("|------|-------------------|")
    for mode in modes:
        wall = summarise_install(RESULTS / f"mode-{mode}")
        print(f"| {mode} | {fmt(_median(wall))} |")

    print("\n## Read-heavy (oha, home page, 20s per data point)\n")
    print("| Mode | c | rps | p50 (ms) | p99 (ms) | 2xx % |")
    print("|------|---|-----|----------|----------|-------|")
    for mode in modes:
        r = summarise_read(RESULTS / f"mode-{mode}")
        for c in sorted(r):
            e = r[c]
            print(
                f"| {mode} | {c} | {fmt(e.get('rps'))} | {fmt(e.get('p50'))} | "
                f"{fmt(e.get('p99'))} | {fmt(e.get('ok_pct'))} |"
            )

    print("\n## Write-heavy (parallel wp post create clients)\n")
    print("| Mode | c | write rps | replica catchup (ms) | replicated % |")
    print("|------|---|-----------|----------------------|--------------|")
    for mode in modes:
        w = summarise_write(RESULTS / f"mode-{mode}")
        for c in sorted(w):
            e = w[c]
            print(
                f"| {mode} | {c} | {fmt(e.get('rps'))} | "
                f"{fmt(e.get('catchup_ms'))} | {fmt(e.get('vis_pct'))} |"
            )


if __name__ == "__main__":
    main()
