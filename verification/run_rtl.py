"""Build and run the Icarus RTL regression using a temporary directory."""

import argparse
import random
import re
import subprocess
import tempfile
from pathlib import Path

from mlkem import N, Q, ZETAS, transform
from stream_vectors import write_vectors
from keygen_vectors import write_keygen_vectors
from decrypt_vectors import write_decrypt_vectors
from encrypt_vectors import write_encrypt_vectors
from kem_vectors import write_kem_vectors

ROOT = Path(__file__).resolve().parents[1]


def check_twiddle_rom():
    rom = (ROOT / "rtl/poly/twiddle_rom.sv").read_text(encoding="ascii")
    entries = re.findall(r"7'd(\d+): w = 12'd(\d+);", rom)
    expected = [(str(i), str(w * (1 << 16) % Q)) for i, w in enumerate(ZETAS)]
    if entries != expected:
        raise SystemExit("Twiddle ROM differs from 17^BitRev7(i) * 2^16 mod 3329")


def schoolbook(a, b):
    result = [0] * N
    for i, x in enumerate(a):
        for j, y in enumerate(b):
            degree = i + j
            result[degree % N] += x * y if degree < N else -x * y
    return [x % Q for x in result]


def impulse(i):
    return [int(j == i) for j in range(N)]


def transform_stages(poly, inverse):
    values = poly.copy()
    index = 127 if inverse else 1
    widths = (2, 4, 8, 16, 32, 64, 128)
    for length in widths if inverse else reversed(widths):
        for start in range(0, N, 2 * length):
            w = ZETAS[index]
            index += -1 if inverse else 1
            for j in range(start, start + length):
                a, b = values[j], values[j + length]
                values[j] = (a + (b if inverse else w * b)) % Q
                values[j + length] = (w * (b - a) if inverse else a - w * b) % Q
        yield values.copy()


def generate_vectors(path, seed, corrupt):
    rng = random.Random(seed)
    pairs = [(impulse(255), impulse(1)), (impulse(0), [Q - 1] * N), ([0] * N, impulse(255))]
    for _ in range(8):
        pairs.append(tuple([rng.randrange(Q) for _ in range(N)] for _ in range(2)))
    with path.open("w", encoding="ascii") as out:
        for i, (a, b) in enumerate(pairs):
            at, bt = transform(a), transform(b)
            product = schoolbook(a, b)
            product_ntt = transform(product)
            if corrupt and i == 0:
                product[0] = 0
            arrays = [
                a, b, at, bt, product, product_ntt,
                [(x + y) % Q for x, y in zip(a, b)],
                [(x - y) % Q for x, y in zip(a, b)],
                *transform_stages(a, False), *transform_stages(at, True),
            ]
            for array in arrays:
                print(" ".join(f"{x:03x}" for x in array), file=out)
    return len(pairs)


def simulate(bench, build, *arguments, parameters=()):
    sources = [
        ROOT / "rtl/pkg/kyber_pkg.sv",
        *sorted((ROOT / "rtl/arith").glob("*.sv")),
        *sorted((ROOT / "rtl/poly").glob("*.sv")),
        *sorted((ROOT / "rtl/hash").glob("*.sv")),
        *sorted((ROOT / "rtl/sample").glob("*.sv")),
        *sorted((ROOT / "rtl/codec").glob("*.sv")),
        *sorted((ROOT / "rtl/kem").glob("*.sv")),
        *sorted((ROOT / "rtl/io").glob("*.sv")),
        ROOT / "fpga/mlkem_bd.v",
        ROOT / f"tb/{bench}.sv",
    ]
    binary = build / f"{bench}.vvp"
    overrides = [f"-P{bench}.{key}={value}" for key, value in parameters]
    subprocess.run(["iverilog", "-g2012", "-s", bench, *overrides, "-o", binary, *sources], check=True)
    subprocess.run(["vvp", "-i", binary, *arguments], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=203)
    parser.add_argument("--corrupt", action="store_true", help="corrupt one temporary expected result")
    parser.add_argument("--exhaustive", action="store_true", help="sweep all 3329 squared operand pairs")
    parser.add_argument("--acvp", type=Path, action="append", default=[], help="add key-check vectors from an ACVP projection")
    parser.add_argument("--keygen-acvp", type=Path, help="compare K-PKE KeyGen against this NIST keyGen projection")
    parser.add_argument("--keygen-cases", type=int, choices=range(1, 26), metavar="1..25", default=1)
    parser.add_argument("--keygen-only", action="store_true", help="run the K-PKE KeyGen bench alone")
    parser.add_argument("--decrypt-acvp", type=Path, help="compare K-PKE Decrypt against this NIST encapDecap projection")
    parser.add_argument("--decrypt-only", action="store_true", help="run the K-PKE Decrypt bench alone")
    parser.add_argument("--encrypt-acvp", type=Path, help="compare K-PKE Encrypt against this NIST encapDecap projection")
    parser.add_argument("--encrypt-only", action="store_true", help="run the K-PKE Encrypt bench alone")
    parser.add_argument("--kem-only", action="store_true", help="run the complete ML-KEM bench alone")
    parser.add_argument("--kem-full-acvp", action="store_true", help="replay all external KEM operation cases")
    parser.add_argument("--kem-level", type=int, choices=(512, 768, 1024), help="restrict the complete ML-KEM bench to one parameter set")
    parser.add_argument("--axi-only", action="store_true", help="run the AXI wrapper bench alone")
    parser.add_argument("--banked-only", action="store_true", help="run the banked NTT variants alone")
    parser.add_argument("--streams-only", action="store_true", help="run the hash, sampler and codec bench alone")
    parser.add_argument("--ntt-lanes", type=int, choices=(0, 1, 2, 4), default=0,
                        help="select the transform engine for K-PKE, KEM and AXI benches")
    args = parser.parse_args()
    if args.kem_full_acvp and not (args.keygen_acvp and args.acvp):
        parser.error("--kem-full-acvp requires both --keygen-acvp and --acvp projections")
    print(f"RTL regression seed {args.seed}", flush=True)
    check_twiddle_rom()
    with tempfile.TemporaryDirectory(prefix="mlkem-rtl-") as directory:
        build = Path(directory)
        if args.keygen_only:
            run_keygen(build, args)
            return
        if args.decrypt_only:
            run_decrypt(build, args)
            return
        if args.encrypt_only:
            run_encrypt(build, args)
            return
        if args.kem_only:
            run_kem(build, args)
            return
        if args.axi_only:
            run_axi(build, args)
            return
        if args.streams_only:
            run_streams(build, args)
            return
        vectors = build / "poly.hex"
        count = generate_vectors(vectors, args.seed, args.corrupt)
        if args.banked_only:
            run_banked(build, vectors, count)
            return
        arithmetic_args = [f"+seed={args.seed}"]
        if args.exhaustive:
            arithmetic_args.append("+exhaustive")
        simulate("tb_mod_arith", build, *arithmetic_args)
        simulate("tb_poly_scalar", build, f"+vectors={vectors}", f"+cases={count}")
        run_banked(build, vectors, count)
        run_streams(build, args)
        run_keygen(build, args)
        run_decrypt(build, args)
        run_encrypt(build, args)
        run_kem(build, args)
        run_axi(build, args)


def run_keygen(build, args):
    path = build / "keygen.txt"
    write_keygen_vectors(path, args.seed, args.keygen_acvp, args.keygen_cases)
    simulate("tb_kpke_keygen", build, f"+vectors={path}", f"+seed={args.seed}",
             parameters=[("NTT_LANES", args.ntt_lanes)])


def run_decrypt(build, args):
    path = build / "decrypt.txt"
    write_decrypt_vectors(path, args.seed, args.decrypt_acvp)
    simulate("tb_kpke_decrypt", build, f"+vectors={path}", f"+seed={args.seed}",
             parameters=[("NTT_LANES", args.ntt_lanes)])


def run_encrypt(build, args):
    path = build / "encrypt.txt"
    write_encrypt_vectors(path, args.seed, args.encrypt_acvp)
    simulate("tb_kpke_encrypt", build, f"+vectors={path}", f"+seed={args.seed}",
             parameters=[("NTT_LANES", args.ntt_lanes)])


def run_kem(build, args):
    path = build / "kem.txt"
    ed_vectors = args.acvp[0] if args.acvp else None
    level = None if args.kem_level is None else (args.kem_level - 512) // 256
    write_kem_vectors(path, args.seed, args.keygen_acvp, ed_vectors, args.kem_full_acvp, level)
    simulate("tb_mlkem_core", build, f"+vectors={path}", parameters=[("NTT_LANES", args.ntt_lanes)])


def run_axi(build, args):
    path = build / "axi.txt"
    write_kem_vectors(path, args.seed, args.keygen_acvp, None, only_level=0)
    simulate("tb_mlkem_axi", build, f"+vectors={path}", parameters=[("NTT_LANES", args.ntt_lanes)])


def run_streams(build, args):
    path = build / "streams.txt"
    write_vectors(path, args.seed, args.acvp)
    simulate("tb_mlkem_streams", build, f"+vectors={path}", f"+seed={args.seed}")


def run_banked(build, vectors, count):
    for lanes in (1, 2, 4):
        for bridged in (0, 1):
            simulate("tb_ntt_banked", build, f"+vectors={vectors}", f"+cases={count}",
                     parameters=[("LANES", lanes), ("BRIDGED", bridged)])


if __name__ == "__main__":
    main()
