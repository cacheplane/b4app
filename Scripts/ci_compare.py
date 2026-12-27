"""Compare two fixed windows of CI runs collected by ci_timings.py, including retries."""
import argparse
from collections import Counter, defaultdict
import json
from statistics import median

from ci_timings import attempts, parse, seconds


def windows(rows, first_after, size):
    """Use creation order, keeping every attempt with its original run."""
    groups = defaultdict(list)
    for row in rows:
        groups[row["run"]].append(row)
    ids = sorted(groups, key=lambda i: (parse(groups[i][0]["run_created_at"]), i))
    cut = ids.index(first_after)
    if size < 1 or cut < size or len(ids) - cut < size:
        raise ValueError(f"Need {size} on each side, found {cut} before and {len(ids) - cut} after")
    return [[rollup(groups[i]) for i in part]
            for part in (ids[cut-size:cut], ids[cut:cut+size])]


def rollup(jobs):
    clocks = attempts(jobs)
    last = clocks[-1]
    run = last["run"]
    if (not last["conclusion"] or [c["attempt"] for c in clocks] != list(range(1, last["attempt"] + 1))
            or any(not j["completed_at"] for j in jobs if j["runner"] and not j["reused"])):
        raise ValueError(f"Incomplete data for run {run}")
    active = [j for j in jobs if not j["reused"] and j["started_at"] and j["conclusion"] != "skipped"]
    mac = [j for j in active if j["runner_class"] == "macos"]
    layout = any(s["name"] == "iOS navigation and banner regression tests" and s["conclusion"] != "skipped"
                 for j in mac for s in j["steps"])
    route = "layout" if layout else "other-mac" if mac else "no-mac"
    end = max((j["completed_at"] for j in jobs if j["completed_at"] and not j["reused"]),
              key=parse, default=None)
    return dict(run=run, attempts=len(clocks), route=last["event"] + "/" + route,
                conclusion=last["conclusion"], wall=seconds(jobs[0]["run_created_at"], end),
                mac=sum(c["seconds"].get("macos", 0) for c in clocks),
                linux=sum(c["seconds"].get("linux", 0) for c in clocks),
                unsuccessful=sum(sum(c["seconds"].values()) for c in clocks if c["conclusion"] != "success"))


def report(runs):
    wall = [r["wall"] for r in runs if r["wall"] is not None]
    return dict(runs=len(runs), retries=sum(r["attempts"] - 1 for r in runs),
                results=Counter(r["conclusion"] for r in runs),
                median_wall_seconds=median(wall) if wall else None, observed_spans=len(wall),
                **{k + "_minutes": round(sum(r[k] for r in runs) / 60, 2)
                   for k in ("mac", "linux", "unsuccessful")})


def compare(before, after):
    routes = sorted({r["route"] for r in before + after})
    return {name: {"total": report(runs),
                   "by_route": {route: report([r for r in runs if r["route"] == route]) for route in routes},
                   "runs": runs} for name, runs in (("before", before), ("after", after))}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("observations")
    parser.add_argument("--first-after", type=int, required=True, help="first workflow run ID in the new window")
    parser.add_argument("--size", type=int, default=20)
    args = parser.parse_args()
    with open(args.observations) as source:
        try:
            print(json.dumps(compare(*windows(json.load(source), args.first_after, args.size)), indent=2))
        except ValueError as error:
            parser.error(str(error))
