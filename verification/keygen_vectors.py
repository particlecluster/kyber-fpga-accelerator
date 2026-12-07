"""Generate output fixtures for the deterministic K-PKE KeyGen controller."""

import json
import random

from mlkem import keygen


def write_keygen_vectors(path, seed, acvp_file, cases_per_level):
    rng = random.Random(seed)
    if acvp_file:
        projection = json.loads(acvp_file.read_text(encoding="utf-8-sig"))
        groups = {group["parameterSet"]: group["tests"] for group in projection["testGroups"]}

    with path.open("w", encoding="ascii") as out:
        for level, set_name in enumerate(("ML-KEM-512", "ML-KEM-768", "ML-KEM-1024")):
            rank = level + 2
            for case in range(cases_per_level):
                if acvp_file:
                    test = groups[set_name][case]
                    d, ek, dk = (bytes.fromhex(test[field]) for field in ("d", "ek", "dk"))
                else:
                    d = rng.randbytes(32)
                    ek, dk = keygen(rank, d, rng.randbytes(32))
                print(level, *d, *dk[:384 * rank], *ek, file=out)
        print(9, file=out)
