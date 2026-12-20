"""Evaluate only synthetic ranking. One process per quant. Never controls the Mac."""
import argparse
import json
import math
import time
import http.client
from .core import Control, Scene
from .model import ROOT, rank


def percentile(values, p):
    return sorted(values)[math.ceil(p*len(values))-1] if values else None


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("--repeat", type=int, default=3, choices=range(1, 21))
    args = cli.parse_args()
    cases = json.loads((ROOT / "eval/cases.json").read_text())
    timings, bad, errors = [], [], 0
    wrong_select = no_match = 0
    warm = Scene((Control("n1", "Home"),))
    rank("Go Home", warm)
    for run in range(args.repeat):
        for i, (goal, labels, expected) in enumerate(cases, 1):
            ui = Scene(tuple(Control(f"n{j}", label) for j, label in enumerate(labels, 1)))
            start = time.perf_counter()
            try:
                result = rank(goal, ui)
            except (ValueError, KeyError, IndexError, TypeError, OSError, http.client.HTTPException):
                errors += 1
                result = None
            timings.append(round((time.perf_counter()-start)*1000, 2))
            if not expected:
                no_match += 1
                wrong_select += int(bool(result))
            if result != expected:
                bad.append({"run": run+1, "case": i, "expected": expected, "got": result})
    print(json.dumps(dict(requests=len(timings), errors=errors, correct=len(timings)-len(bad),
                          abstention_cases=no_match, false_selections=wrong_select,
                          p50_ms=percentile(timings, .5), p95_ms=percentile(timings, .95),
                          misses=bad), indent=2))


if __name__ == "__main__":
    main()
