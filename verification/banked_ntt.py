"""Check a fixed eight-bank address map for pipelined ML-KEM NTT schedules."""

import argparse
import random
from collections import Counter

from verification.mlkem import N, Q, ZETAS, transform


def bank_of(index):
    return ((index >> 6) ^ (index >> 3) ^ index) & 7


def coefficient_index(bank, row):
    return (row << 3) | (bank ^ (row & 7) ^ (row >> 3))


def stage_groups(stage, lanes):
    distance = 1 << stage
    partner_bit = bank_of(distance)
    for row in range(32):
        pairs = []
        for bank in range(8):
            if bank & partner_bit:
                continue
            index = coefficient_index(bank, row)
            left = index & ~distance
            pairs.append((left, left | distance))
        for offset in range(0, len(pairs), lanes):
            yield pairs[offset:offset + lanes]


def execute(values, inverse, lanes, writeback):
    """Execute the scheduled butterflies and check bank demand and write visibility."""
    resident = [list(values), [None] * N]
    valid = [[-1] * N, [None] * N]
    read_count = Counter()
    write_count = Counter()
    cycle = 0
    source = 0
    for stage in range(1, 8) if inverse else range(7, 0, -1):
        destination = 1 - source
        valid[destination] = [None] * N
        for group in stage_groups(stage, lanes):
            for left, right in group:
                assert valid[source][left] < cycle and valid[source][right] < cycle
                assert valid[destination][left] is None and valid[destination][right] is None
                for index in (left, right):
                    read_count[cycle, source, bank_of(index)] += 1
                    write_count[cycle + writeback, destination, bank_of(index)] += 1
                    valid[destination][index] = cycle + writeback
                block = left >> (stage + 1)
                twiddle = (256 >> stage) - 1 - block if inverse else (128 >> stage) + block
                w = ZETAS[twiddle]
                a, b = resident[source][left], resident[source][right]
                if inverse:
                    x, y = a + b, w * (b - a)
                    if stage == 7:
                        x, y = x * 3303, y * 3303
                else:
                    x, y = a + w * b, a - w * b
                resident[destination][left], resident[destination][right] = x % Q, y % Q
            cycle += 1
        assert all(t is not None for t in valid[destination])
        cycle += writeback
        source = destination
    assert max(read_count.values()) == max(write_count.values()) == 1
    return resident[source], cycle


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--writeback", type=int, default=2, choices=range(1, 17), metavar="1..16")
    args = parser.parse_args()
    assert {coefficient_index(bank, row) for bank in range(8) for row in range(32)} == set(range(N))
    rng = random.Random(203)
    polynomials = [[0] * N, [Q - 1] * N] + [[rng.randrange(Q) for _ in range(N)] for _ in range(8)]
    for lanes in (1, 2, 4):
        for inverse in (False, True):
            for values in polynomials:
                expected = transform(values, inverse)
                actual, cycles = execute(values, inverse, lanes, args.writeback)
                assert actual == expected
            print(f"PASS: {lanes} lane(s), {'inverse' if inverse else 'forward'}, {cycles} scheduled cycles")


if __name__ == "__main__":
    main()
