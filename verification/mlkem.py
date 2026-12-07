"""Deterministic FIPS 203 simulation oracle. Python operations are variable-time."""

from hashlib import sha3_256, sha3_512, shake_128, shake_256

Q = 3329
N = 256
PARAMS = {2: (3, 10, 4), 3: (2, 10, 4), 4: (2, 11, 5)}


def zeta(i):
    return pow(17, int(f"{i:07b}"[::-1], 2), Q)


ZETAS = tuple(map(zeta, range(128)))


def transform(poly, inverse=False):
    out = list(poly)
    index = 127 if inverse else 1
    widths = (2, 4, 8, 16, 32, 64, 128)
    for width in widths if inverse else reversed(widths):
        for start in range(0, N, 2 * width):
            w = ZETAS[index]
            index += -1 if inverse else 1
            for j in range(start, start + width):
                a, b = out[j], out[j + width]
                if inverse:
                    x, y = a + b, w * (b - a)
                else:
                    x, y = a + w * b, a - w * b
                out[j], out[j + width] = x % Q, y % Q
    return [(v * 3303) % Q for v in out] if inverse else out


def dot(row, vector):
    result = [0] * N
    for left, right in zip(row, vector, strict=True):
        for i in range(0, N, 2):
            a, b = left[i:i + 2]
            c, d = right[i:i + 2]
            gamma = ZETAS[64 + i // 4] * (-1 if i % 4 else 1)
            result[i] = (result[i] + a*c + gamma*b*d) % Q
            result[i+1] = (result[i+1] + a*d + b*c) % Q
    return result


def add(a, b):
    return [(x + y) % Q for x, y in zip(a, b, strict=True)]


def encode(poly, width):
    word = sum(x << (i * width) for i, x in enumerate(poly))
    return word.to_bytes(32 * width, "little")


def decode(data, width):
    word = int.from_bytes(data, "little")
    return [(word >> (i * width)) & ((1 << width) - 1) for i in range(N)]


def compress(poly, width):
    return encode([(((x << width) + Q // 2) // Q) % (1 << width) for x in poly], width)


def decompress(data, width):
    return [(x * Q + (1 << (width - 1))) >> width for x in decode(data, width)]


def noise(seed, nonce, eta):
    data = shake_256(seed + bytes([nonce])).digest(64 * eta)
    word = int.from_bytes(data, "little")
    mask = (1 << eta) - 1
    result = []
    for _ in range(N):
        result.append(((word & mask).bit_count() - ((word >> eta) & mask).bit_count()) % Q)
        word >>= 2 * eta
    return result


def uniform(rho, column, row):
    stream = shake_128(rho + bytes([column, row]))
    result = []
    offset = 0
    while len(result) < N:
        block = stream.digest(offset + 168)[offset:]
        offset += 168
        for i in range(0, 168, 3):
            word = int.from_bytes(block[i:i+3], "little")
            result.extend(x for x in (word & 4095, word >> 12) if x < Q)
    return result[:N]


def keygen(k, d, z):
    if len(d) != 32 or len(z) != 32:
        raise ValueError("expected 32-byte d and z")
    eta, _, _ = PARAMS[k]
    expanded = sha3_512(d + bytes([k])).digest()
    rho, sigma = expanded[:32], expanded[32:]
    s = [transform(noise(sigma, i, eta)) for i in range(k)]
    public = []
    for row in range(k):
        matrix_row = [uniform(rho, col, row) for col in range(k)]
        public.append(add(dot(matrix_row, s), transform(noise(sigma, k + row, eta))))
    ek = b"".join(encode(p, 12) for p in public) + rho
    return ek, b"".join(encode(p, 12) for p in s) + ek + sha3_256(ek).digest() + z


def valid_ek(k, ek):
    return len(ek) == 384*k + 32 and all(
        max(decode(ek[i:i+384], 12)) < Q for i in range(0, 384*k, 384)
    )


def valid_dk(k, dk):
    return len(dk) == 768*k + 96 and sha3_256(dk[384*k:-64]).digest() == dk[-64:-32]


def encrypt(k, ek, message, coins):
    eta, du, dv = PARAMS[k]
    rho = ek[-32:]
    r = [transform(noise(coins, i, eta)) for i in range(k)]
    u = []
    for col in range(k):
        column = [uniform(rho, col, row) for row in range(k)]
        u.append(add(transform(dot(column, r), True), noise(coins, k + col, 2)))
    public = [decode(ek[i:i+384], 12) for i in range(0, 384*k, 384)]
    v = add(add(transform(dot(public, r), True), noise(coins, 2*k, 2)), decompress(message, 1))
    return b"".join(compress(p, du) for p in u) + compress(v, dv)


def encaps(k, ek, message):
    if not valid_ek(k, ek) or len(message) != 32:
        raise ValueError("invalid encapsulation input")
    expanded = sha3_512(message + sha3_256(ek).digest()).digest()
    return expanded[:32], encrypt(k, ek, message, expanded[32:])


def decrypt(k, dk_pke, ct):
    _, du, dv = PARAMS[k]
    stride = 32 * du
    u = [transform(decompress(ct[i:i+stride], du)) for i in range(0, k*stride, stride)]
    v = decompress(ct[k*stride:], dv)
    s = [[x % Q for x in decode(dk_pke[i:i+384], 12)] for i in range(0, 384*k, 384)]
    product = transform(dot(s, u), True)
    return compress([(a-b) % Q for a, b in zip(v, product)], 1)


def decaps(k, dk, ct):
    _, du, dv = PARAMS[k]
    if not valid_dk(k, dk) or len(ct) != 32*(k*du + dv):
        raise ValueError("invalid decapsulation input")
    message = decrypt(k, dk[:384*k], ct)
    expanded = sha3_512(message + dk[-64:-32]).digest()
    expected = encrypt(k, dk[384*k:-64], message, expanded[32:])
    fallback = shake_256(dk[-32:] + ct).digest(32)
    return expanded[:32] if expected == ct else fallback
