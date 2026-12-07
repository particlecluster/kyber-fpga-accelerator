"""Verify a loaded PYNQ-Z2 overlay and optionally record per-operation latency."""

import argparse
import csv
from contextlib import nullcontext
from pathlib import Path
from time import perf_counter_ns

from sw.mlkem_driver import LEVELS, MLKEM, PynqTransport, SimulationTransport


def verify_jobs(device, jobs, writer):
    reference = MLKEM(SimulationTransport())

    def measured(operation, level, call, *args):
        start = perf_counter_ns()
        result = call(*args, level=level)
        elapsed = perf_counter_ns() - start
        if writer:
            writer.writerow((operation, level, elapsed, device.transport.last_cycles))
        return result

    for number in range(jobs):
        level = tuple(LEVELS)[number % len(LEVELS)]
        ek_fpga, dk_fpga = measured("keygen", level, device.keygen)
        ek_cpu, dk_cpu = reference.keygen(level)

        ciphertext, expected = reference.encaps(ek_fpga, level)
        if measured("decaps", level, device.decaps, dk_fpga, ciphertext) != expected:
            raise RuntimeError(f"job {number} failed CPU encapsulation and FPGA decapsulation")

        ciphertext, secret = measured("encaps", level, device.encaps, ek_cpu)
        if reference.decaps(dk_cpu, ciphertext, level) != secret:
            raise RuntimeError(f"job {number} failed FPGA encapsulation and CPU decapsulation")

        changed = bytes([ciphertext[0] ^ 1]) + ciphertext[1:]
        fallback = reference.decaps(dk_cpu, changed, level)
        if measured("decaps_modified", level, device.decaps, dk_cpu, changed) != fallback:
            raise RuntimeError(f"job {number} failed implicit rejection")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bitstream", type=Path)
    parser.add_argument("--jobs", type=int, default=3, help="iterations cycling through all parameter sets")
    parser.add_argument("--csv", type=Path, help="write operation, parameter set, wall latency and FPGA cycles")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    if not args.bitstream.is_file() or not args.bitstream.with_suffix(".hwh").is_file():
        parser.error("the bitstream requires a matching .hwh file")

    from pynq import MMIO, Overlay

    overlay = Overlay(str(args.bitstream))
    core = overlay.ip_dict["mlkem"]
    dma = overlay.ip_dict["dma"]
    transport = PynqTransport(MMIO(core["phys_addr"], core["addr_range"]), MMIO(dma["phys_addr"], dma["addr_range"]))
    with (args.csv.open("x", newline="", encoding="ascii") if args.csv else nullcontext()) as report:
        writer = csv.writer(report) if report else None
        if writer:
            writer.writerow(("operation", "level", "wall_ns", "fpga_cycles"))
        verify_jobs(MLKEM(transport), args.jobs, writer)
    print(f"PASS: {args.jobs} jobs, both interoperability directions and implicit rejection")


if __name__ == "__main__":
    main()
