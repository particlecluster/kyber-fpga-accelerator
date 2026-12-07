"""Build end-to-end hardware ML-KEM fixtures with independent expected outputs."""

import json
import random

from mlkem import decaps, encaps, keygen


def write_kem_vectors(path, seed, keygen_file, encap_file, full_acvp=False, only_level=None):
    rng = random.Random(seed)
    kg_groups = {}
    ed_groups = {}
    if keygen_file:
        projection = json.loads(keygen_file.read_text(encoding="utf-8-sig"))
        kg_groups = {group["parameterSet"]: group["tests"] for group in projection["testGroups"]}
    if encap_file:
        projection = json.loads(encap_file.read_text(encoding="utf-8-sig"))
        ed_groups = {
            (group.get("function"), group["parameterSet"]): group["tests"]
            for group in projection["testGroups"]
        }

    with path.open("w", encoding="ascii") as out:
        def record(level, operation, frame, result, error=0, timing=0):
            print(level, operation, len(frame), len(result), error, timing, *frame, *result, file=out)

        for level, name in enumerate(("ML-KEM-512", "ML-KEM-768", "ML-KEM-1024")):
            if only_level is not None and level != only_level:
                continue
            rank = level + 2
            if kg_groups:
                vector = kg_groups[name][0]
                d, z, ek, dk = (bytes.fromhex(vector[field]) for field in ("d", "z", "ek", "dk"))
            else:
                d, z = rng.randbytes(32), rng.randbytes(32)
                ek, dk = keygen(rank, d, z)
            record(level, 0, d + z, ek + dk)
            if full_acvp:
                for test in kg_groups[name][1:]:
                    d, z, ek, dk = (bytes.fromhex(test[field]) for field in ("d", "z", "ek", "dk"))
                    record(level, 0, d + z, ek + dk)
            if ed_groups:
                vector = ed_groups["encapsulation", name][0]
                ek, dk, message, ciphertext, secret = (
                    bytes.fromhex(vector[field]) for field in ("ek", "dk", "m", "c", "k")
                )
            else:
                message = rng.randbytes(32)
                secret, ciphertext = encaps(rank, ek, message)
            record(level, 1, ek + message, ciphertext + secret)
            record(level, 2, dk + ciphertext, secret, timing=1)
            mutated = bytes([ciphertext[0] ^ 1]) + ciphertext[1:]
            record(level, 2, dk + mutated, decaps(rank, dk, mutated), timing=2)
            record(level, 1, b"\xff\xff" + ek[2:] + message, b"", error=1)
            invalid_dk = dk[:-64] + bytes([dk[-64] ^ 1]) + dk[-63:]
            record(level, 2, invalid_dk + ciphertext, b"", error=1)
            record(level, 2, dk + ciphertext[:-1], b"", error=1)
            if ed_groups:
                decap_vectors = ed_groups["decapsulation", name]
                if not full_acvp:
                    decap_vectors = [
                        next(test for test in decap_vectors if test["reason"] == reason)
                        for reason in ("valid decapsulation", "modified ciphertext")
                    ]
                for test in decap_vectors:
                    record(level, 2, bytes.fromhex(test["dk"] + test["c"]), bytes.fromhex(test["k"]))
                if full_acvp:
                    for test in ed_groups["encapsulation", name][1:]:
                        ek, m, ct, secret = (bytes.fromhex(test[field]) for field in ("ek", "m", "c", "k"))
                        record(level, 1, ek + m, ct + secret)
        print(9, file=out)
