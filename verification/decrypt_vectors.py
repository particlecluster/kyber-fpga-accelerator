"""Generate K-PKE Decrypt fixtures from Python or pinned NIST encapsulation cases."""

import json
import random

from mlkem import decrypt, encaps, keygen


def write_decrypt_vectors(path, seed, acvp_file):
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
                    dk, ciphertext, message = (bytes.fromhex(test[name]) for name in ("dk", "c", "m"))
                    print(level, *dk[:384 * rank], *ciphertext, *message, file=out)
            else:
                ek, dk = keygen(rank, rng.randbytes(32), rng.randbytes(32))
                dk_pke = dk[:384 * rank]
                for message in (bytes(32), bytes([255]) * 32, rng.randbytes(32)):
                    _, ciphertext = encaps(rank, ek, message)
                    print(level, *dk_pke, *ciphertext, *message, file=out)
                ct_size = len(ciphertext)
                for raw in (bytes(ct_size), bytes([255]) * ct_size, rng.randbytes(ct_size)):
                    print(level, *dk_pke, *raw, *decrypt(rank, dk_pke, raw), file=out)
        print(9, file=out)
