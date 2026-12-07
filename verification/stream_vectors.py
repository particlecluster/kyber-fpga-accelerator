"""Generate byte-stream and coefficient fixtures for the RTL regression."""

import json
import random
from hashlib import sha3_256, sha3_512, shake_128, shake_256

from mlkem import N, Q, compress, decode, decompress, encode, keygen, noise, uniform


def write_vectors(path, seed, acvp_files):
    rng = random.Random(seed)

    with path.open("w", encoding="ascii") as out:
        def record(*values):
            print(*values, file=out)

        for mode, (hash_fn, rate) in enumerate(
            ((shake_256, 136), (sha3_256, 136), (sha3_512, 72), (shake_128, 168))
        ):
            for length in (0, 1, rate - 1, rate, rate + 1, 2 * rate + 3):
                message = rng.randbytes(length)
                digest = hash_fn(message).digest(rate * 2 + 1) if mode in (0, 3) else hash_fn(message).digest()
                record(0, mode, length, len(digest), *message, *digest)
        record(0, 3, 0, 0)

        for mode in range(3):
            for column, row in ((0, 2), (2, 0), (255, 1)):
                seed_bytes = rng.randbytes(32)
                poly = uniform(seed_bytes, column, row) if mode == 0 else noise(seed_bytes, column, mode + 1)
                record(1, mode, column, row, *seed_bytes, *poly)
        raw = bytes([255]) * 672
        poly = [0, Q - 1] * 128
        raw += encode(poly, 12)
        record(2, len(raw), *raw, *poly)

        for width in (1, 4, 5, 10, 11, 12):
            poly = [0, Q - 1, Q // 2] + [rng.randrange(Q) for _ in range(N - 3)]
            packed = encode(poly, width) if width == 12 else compress(poly, width)
            record(3, 0, width, *poly, *packed)
            packed = rng.randbytes(32 * width)
            coefficients = [x % Q for x in decode(packed, 12)] if width == 12 else decompress(packed, width)
            record(3, 1, width, *coefficients, *packed)

        for level in range(3):
            ek, dk = keygen(level + 2, rng.randbytes(32), rng.randbytes(32))
            for decap, key in enumerate((ek, dk)):
                ct_size = (768, 1088, 1568)[level] if decap else -1
                record(4, decap, level, len(key), ct_size, len(key), 1, *key)
                corrupted = bytearray(key)
                if decap:
                    corrupted[-64] ^= 1
                else:
                    corrupted[0:2] = b"\xff\xff"
                record(4, decap, level, len(key), ct_size, len(key), 0, *corrupted)
                record(4, decap, level, len(key) - 1, ct_size, 0, 0)
                if decap:
                    record(4, decap, level, len(key), ct_size + 1, 0, 0)

        for file in acvp_files:
            projection = json.loads(file.read_text(encoding="utf-8-sig"))
            for group in projection["testGroups"]:
                operation = group.get("function")
                if operation not in ("encapsulationKeyCheck", "decapsulationKeyCheck"):
                    continue
                decap = int(operation == "decapsulationKeyCheck")
                level = {"ML-KEM-512": 0, "ML-KEM-768": 1, "ML-KEM-1024": 2}[group["parameterSet"]]
                for test in group["tests"]:
                    key = bytes.fromhex(test["dk" if decap else "ek"])
                    record(4, decap, level, len(key), -1, len(key), int(test["testPassed"]), *key)
        record(9)
