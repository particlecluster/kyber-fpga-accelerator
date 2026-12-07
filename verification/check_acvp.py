"""Check NIST ML-KEM internalProjection JSON files supplied on the command line."""

import argparse
import json
from collections import Counter
from pathlib import Path

from mlkem import decaps, encaps, keygen, valid_dk, valid_ek


def check(group, test):
    k = {"ML-KEM-512": 2, "ML-KEM-768": 3, "ML-KEM-1024": 4}[group["parameterSet"]]
    data = {key: bytes.fromhex(test[key]) for key in ("ek", "dk", "d", "z", "c", "k", "m") if key in test}
    op = group.get("function", "keyGen")
    if op == "keyGen":
        return keygen(k, data["d"], data["z"]) == (data["ek"], data["dk"])
    if op == "encapsulation":
        return encaps(k, data["ek"], data["m"]) == (data["k"], data["c"])
    if op == "decapsulation":
        return decaps(k, data["dk"], data["c"]) == data["k"]
    if op == "encapsulationKeyCheck":
        return valid_ek(k, data["ek"]) == test["testPassed"]
    if op == "decapsulationKeyCheck":
        return valid_dk(k, data["dk"]) == test["testPassed"]
    raise ValueError(f"Unknown ACVP function {op}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="+")
    counts = Counter()
    for path in parser.parse_args().files:
        for group in json.loads(path.read_text(encoding="utf-8-sig"))["testGroups"]:
            for test in group["tests"]:
                if not check(group, test):
                    raise SystemExit(f"{path.name}: group {group['tgId']}, case {test['tcId']} failed")
                counts[group.get("function", "keyGen")] += 1
    if not counts:
        raise SystemExit("No tests found")
    print(dict(counts), "total", sum(counts.values()))
