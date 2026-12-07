"""Generate K-PKE Encrypt fixtures from Python or NIST encapsulation cases."""

import json
import random
from hashlib import sha3_256, sha3_512

from mlkem import encrypt, keygen


def write_encrypt_vectors(path, seed, acvp_file):
    rng = random.Random(seed)
    groups = {}
    if acvp_file:
        projection = json.loads(acvp_file.read_text(encoding="utf-8-sig"))
        groups = {
            group["parameterSet"]: group["tests"]
            for group in projection["testGroups"]
            if group.get("function") == "encapsulation"
        }

    with path.open("w", encoding="ascii") as out:
        for level, set_name in enumerate(("ML-KEM-512", "ML-KEM-768", "ML-KEM-1024")):
            rank = level + 2
            if acvp_file:
                for test in groups[set_name][:2]:
                    ek, ciphertext, message = (bytes.fromhex(test[name]) for name in ("ek", "c", "m"))
                    coins = sha3_512(message + sha3_256(ek).digest()).digest()[32:]
                    print(level, *message, *coins, *ek, *ciphertext, file=out)
            else:
                ek, _ = keygen(rank, rng.randbytes(32), rng.randbytes(32))
                for message in (bytes(32), bytes([255]) * 32, rng.randbytes(32)):
                    coins = rng.randbytes(32)
                    ciphertext = encrypt(rank, ek, message, coins)
                    print(level, *message, *coins, *ek, *ciphertext, file=out)
        print(9, file=out)
