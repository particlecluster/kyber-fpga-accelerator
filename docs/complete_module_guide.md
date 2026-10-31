# ML-KEM FPGA Accelerator — Complete Module Guide

> Based on Truong, Jang & Lee (IEEE Access 2025): *"High-Performance Unified Hardware Architecture for ML-DSA and ML-KEM PQC Standards"* and the FIPS 203 specification.

---

## Architecture Overview

```mermaid
flowchart TD
    subgraph TOP["kyber_top.sv — Top-Level"]
        CTRL["Control Unit (FSM)"]
        subgraph MEM["Polynomial Memory"]
            RAM0["RAM Bank 0"]
            RAM1["RAM Bank 1"]
            RAM2["RAM Bank 2"]
            RAM3["RAM Bank 3"]
            RAM4["RAM Bank 4"]
            RAM5["RAM Bank 5"]
        end
        subgraph UNIPAM["UniPAM — Unified Polynomial Arithmetic Module"]
            subgraph PA1["PolyArith Unit 1"]
                BU1A["BU 1 (Type-A)"]
                COM1["Commutator 1"]
                BU2A["BU 2 (Type-A)"]
                COM2["Commutator 2"]
                BU3A["BU 3 (Type-A)"]
                COM3["Commutator 3"]
                BU4A["BU 4 (Type-A)"]
                TFROM1["TF ROM 1"]
            end
            subgraph PA2["PolyArith Unit 2"]
                BU1B["BU 1 (Type-B)"]
                COM4["Commutator 4"]
                BU2B["BU 2 (Type-B)"]
                COM5["Commutator 5"]
                BU3B["BU 3 (Type-B)"]
                COM6["Commutator 6"]
                BU4B["BU 4 (Type-B)"]
                TFROM2["TF ROM 2"]
            end
        end
        subgraph HASH["Hash Module"]
            HC1["HashCore 1 (SHAKE128, dual Keccak)"]
            HC2["HashCore 2 (SHA3-256 / SHA3-512 / SHAKE256)"]
        end
        SAMP["Sampling Unit (Rejection Sampler)"]
        ENCDEC["Encoder / Decoder"]
        COMP["Compress / Decompress"]
    end
    AXI["AXI4 Interface to PS"] <--> TOP
```

---

## Key Design Decisions from the Paper

| Decision | What the Paper Does | Why |
|---|---|---|
| **Bus Width** | 96 bits internally → 8 ML-KEM coefficients per address | 25% less BRAM than storing each coefficient separately |
| **NTT Architecture** | Folding-pipelined: 4 BUs per PolyArith, each BU handles 2 adjacent NTT stages (odd/even cycles) | Half the BUs of a full MDC pipeline (4 vs 8), nearly same throughput |
| **Modular Reduction** | MUX-based decomposition of 24-bit product into four 12-bit terms with precomputed residues | Avoids Barrett (vulnerable to SCA) and Montgomery overhead |
| **Dual PolyArith** | Two independent arithmetic chains that combine for CWM | Enables parallel NTT of secret + noise vectors; handles Karatsuba CWM |
| **Dual Hash Cores** | HC1 = SHAKE128 (matrix Â gen), HC2 = configurable SHA3 | Matrix Â generation is the bottleneck; dedicated core speeds it up |
| **Keccak Rounds** | 24 CCs per permutation (1 round/cycle) | Standard high-performance choice |
| **NTT Latency** | 165 CC initial + 128 CC per polynomial (pipelined) | State-of-the-art for ML-KEM |
| **CWM** | Karatsuba-optimized: 4 multiplications instead of 5 per pair | Saves one multiplier per coefficient pair |

---

## Complete File List

### 1. Global Parameters & Types

#### `rtl/pkg/kyber_pkg.sv`
**What**: SystemVerilog package containing ALL Kyber constants, type definitions, and parameter sets.

**Contents**:
- `Q = 3329` (modulus)
- `N = 256` (polynomial degree)
- `K` = 2, 3, or 4 (security level: ML-KEM-512/768/1024)
- `ETA1`, `ETA2` (CBD noise parameters per security level)
- `DU`, `DV` (compression bit-widths per security level)
- `COEFF_WIDTH = 12` (bits per coefficient: ⌈log₂(3329)⌉)
- `BUS_WIDTH = 96` (8 coefficients × 12 bits)
- `ZETA = 17` (primitive 256th root of unity mod 3329)
- Typedef for coefficient arrays, polynomial vectors, etc.
- Opcode enum for the control FSM

**Why this exists**: Every other module `import`s this package. Zero magic numbers anywhere in the codebase.

---

### 2. Modular Arithmetic Primitives

#### `rtl/arith/mod_add.sv` ✅ (exists, needs 13-bit fix)
**What**: Combinational modular adder. `(a + b) mod 3329`.

**Key detail**: `sum_raw` MUST be 13 bits (`[12:0]`) to capture the carry. Your current code uses `[11:0]` which silently wraps on overflow.

#### `rtl/arith/mod_sub.sv` ✅ (exists, looks correct)
**What**: Combinational modular subtractor. `(a - b) mod 3329`.

#### `rtl/arith/mod_mul.sv` (in progress)
**What**: Modular multiplier with reduction. `(a × b) mod 3329`.

**Paper's approach (MUX-based, NOT Montgomery, NOT Barrett)**:
The paper decomposes the 24-bit product into four 12-bit nibble groups and uses precomputed residue tables:

```
P[23:0] = a × b

P mod 3329 ≡ P[11:0]
           + (2¹² mod 3329) × P[15:12]     ← 16-to-1 MUX
           + (2¹⁶ mod 3329) × P[19:16]     ← 16-to-1 MUX  
           + (2²⁰ mod 3329) × P[23:20]     ← 10-to-1 MUX (max value is 9)
```

The precomputed constants:
- $2^{12} \bmod 3329 = 767$
- $2^{16} \bmod 3329 = 2799$ (since $2^{12} \equiv 2^9 + 2^8 + 1 \pmod{3329}$)
- $2^{20} \bmod 3329 = 2366$

Each 4-bit nibble selects a precomputed partial residue from a MUX. Then one final addition + one correction subtraction.

**Why not Montgomery**: Montgomery requires storing everything in Montgomery domain and needs a final domain-exit multiply. The MUX approach gives you the REAL answer directly.

**Why not Barrett**: Barrett uses large multipliers for the quotient estimate and is vulnerable to chosen-ciphertext SCA clustering attacks (paper cites [34]).

**Latency**: 1 cycle (registered output for timing closure) or 2 cycles (pipelined for high Fmax).

#### `rtl/arith/mod_red.sv`
**What**: Standalone modular reduction unit. Takes a wider intermediate result (up to 24 bits) and reduces it mod 3329 using the MUX-based method.

**Why separate**: Reused inside `mod_mul`, inside the BU for twiddle multiplication, and inside the compress/decompress logic. The paper integrates compression into this same reduction unit ("Red" block in Fig. 8).

#### `rtl/arith/half_mod.sv`
**What**: Divide-by-2 modular operation. `(a / 2) mod 3329`.

**How**: If `a` is even, result = `a >> 1`. If odd, result = `(a + 3329) >> 1`.

**Why**: The paper's INTT optimization absorbs the final `n⁻¹` multiplication by preprocessing twiddle factors with `2⁻¹` and integrating a divide-by-2 into each BU's adder during GS mode. This eliminates the expensive final pass of multiplying all 256 coefficients by `n⁻¹`.

---

### 3. Butterfly Units

> [!IMPORTANT]
> The BU is the core compute engine. The paper uses TWO types (Type-A, Type-B) that differ in how they handle CWM (coordinate-wise multiplication). For NTT/INTT, both types behave identically.

#### `rtl/ntt/butterfly_a.sv` — Type-A Butterfly Unit
**What**: Configurable radix-2 butterfly supporting 4 modes via 2-bit `ctr` signal.

**Modes** (from Fig. 8a of the paper):
| `ctr` | Mode | Operation |
|---|---|---|
| `2'b00` | **CT (Cooley-Tukey)** | `a' = a + ω·b`, `b' = a - ω·b` (forward NTT) |
| `2'b11` | **GS (Gentleman-Sande)** | `a' = (a+b)`, `b' = (a-b)·ω` (inverse NTT, with ÷2 folded in) |
| `2'b01` | **MAC / Add-Sub** | `a' = a + b`, `b' = a - b` (used for poly_add, poly_sub) |
| `2'b10` | **CWM Phase 1** | Produces intermediate products `f·g` for Karatsuba (Type-A feeds into Type-B) |

**Internal components**: Two 12×12 multipliers, two `mod_add`, two `mod_sub`, one `mod_red`, MUXes controlled by `ctr`.

**Dual-coefficient mode**: Each BU contains two parallel 12-bit datapaths. In ML-KEM mode, it processes 2 coefficients simultaneously (total 8 coefficients across 4 BUs).

**Latency**: 2 cycles (pipelined: multiply in cycle 1, add/sub/reduce in cycle 2).

#### `rtl/ntt/butterfly_b.sv` — Type-B Butterfly Unit
**What**: Same as Type-A for NTT/INTT/add/sub modes. Different wiring for CWM mode.

**CWM difference**: In `ctr = 2'b10` mode, Type-B receives intermediate results from Type-A and completes the Karatsuba computation:

```
// Karatsuba CWM (from equation 1 in the paper):
// h[2i]   = f[2i]·g[2i] + f[2i+1]·g[2i+1]·ζ
// h[2i+1] = (f[2i]+f[2i+1])·(g[2i]+g[2i+1]) - f[2i]·g[2i] - f[2i+1]·g[2i+1]
//
// Type-A computes: f[2i]·g[2i] and f[2i+1]·g[2i+1]
// Type-B computes: the final sums using those intermediate results
```

**Extra hardware**: Simple adders at the output for accumulation during CWM (making it MAC = multiply-accumulate).

#### `rtl/ntt/commutator.sv`
**What**: Data reordering network between butterfly stages.

**How it works**: Contains delay elements (shift registers / small FIFOs) and a 2×2 crossbar switch. The commutator swaps or passes data depending on the current NTT stage.

**Depth**: Commutator `i` (between BU `i` and BU `i+1`) has delay depth = `N / 2^(2i+1)`.
- Commutator 1: depth 64
- Commutator 2: depth 16
- Commutator 3: depth 4
- Commutator 4 (between chains, only for CWM): depth 1

**Control**: A simple counter-based FSM toggles the crossbar switch at the right cycle boundaries based on the current NTT stage being processed.

---

### 4. Twiddle Factor Storage

#### `rtl/ntt/twiddle_rom.sv`
**What**: Dual-port 36Kb BRAM storing all precomputed twiddle factors for both NTT and INTT, arranged in order of use.

**Size**: 512 entries × 24 bits (paper stores both NTT and INTT twiddles, and for the folded pipeline they must be in the exact access order).

**Dual-port**: Delivers 72 bits per CC (3 twiddle factors simultaneously to BUs 2, 3, 4). BU 1 gets its twiddle from a small register file (8 × 24-bit registers).

**INTT twiddles**: Pre-multiplied by `2⁻¹ mod q = 1665` to absorb the divide-by-2 that the paper's GS butterfly optimization requires.

**Output mode**: In double-output BRAM mode, one read port feeds odd-cycle twiddles, other feeds even-cycle twiddles (since each BU handles 2 stages via folding).

#### `sw/golden/gen_twiddles.py`
**What**: Python script that generates all twiddle factor hex files.

**Outputs**:
- `sim/data/twiddles_ntt.hex` — Forward NTT twiddles in pipeline access order
- `sim/data/twiddles_intt.hex` — Inverse NTT twiddles (pre-multiplied by 2⁻¹) in pipeline access order
- `sim/data/twiddles_cwm.hex` — ζ^(2·brv(i)+1) values for CWM

**Computes**: ζ = 17, ζ⁻¹ = 1175 (mod 3329). Bit-reversal permutation for the negacyclic NTT structure. Pipeline-order reindexing for the folded architecture.

---

### 5. NTT / INTT Engine

#### `rtl/ntt/poly_arith.sv` — Single PolyArith Unit
**What**: One complete NTT/INTT/CWM/add/sub processing chain. Contains 4 BUs connected by 3 commutators.

**Architecture** (from Fig. 7, green/blue paths):
```
Input → BU1 → Commutator1 → BU2 → Commutator2 → BU3 → Commutator3 → BU4 → Output
          ↕                    ↕                    ↕                    ↕
       TF_reg[0:1]         TF_ROM_port_A        TF_ROM_port_A        TF_ROM_port_B
```

**Folding mechanism** (Algorithm 1 from the paper):
- Each BU handles 2 NTT stages in alternating cycles:
  - BU 1 → stages 1 (odd cycle) and 2 (even cycle)
  - BU 2 → stages 3 and 4
  - BU 3 → stages 5 and 6
  - BU 4 → stage 7 (odd cycle only, since 7 stages total for 128-point NTT)

**Latency**:
- Initial fill: 165 CCs (first polynomial)
- Pipelined throughput: 128 CCs per additional polynomial

**Modes**:
- `NTT`: CT butterflies, forward twiddles
- `INTT`: GS butterflies, inverse twiddles (with ÷2 absorbed)
- `ADD/SUB`: All 4 BUs as independent adder/subtractors (8 coefficients/CC)
- `CWM`: Combined with the other PolyArith unit (see `unipam.sv`)

#### `rtl/ntt/unipam.sv` — Unified Polynomial Arithmetic Module
**What**: Top-level wrapper containing BOTH PolyArith units and the interconnect for CWM.

**CWM wiring** (red lines in Fig. 7):
When `mode = CWM`, Type-A BUs in PolyArith 1 produce intermediate Karatsuba products, which are routed to Type-B BUs in PolyArith 2 for final accumulation.

**CWM latency**: 32 CCs pipeline time per polynomial multiplication (8 coeff/CC × 32 = 256 coefficients).

**Interface**:
```systemverilog
module unipam (
    input  logic        clk, rst,
    input  logic [2:0]  mode,        // NTT, INTT, CWM, ADD, SUB, COMPRESS, DECOMPOSE
    input  logic [95:0] din_a,       // 8 coefficients from memory
    input  logic [95:0] din_b,       // 8 coefficients from memory (second operand)
    output logic [95:0] dout_a,      // 8 result coefficients (PolyArith 1)
    output logic [95:0] dout_b,      // 8 result coefficients (PolyArith 2)
    output logic        valid_a, valid_b,
    // Memory interface
    output logic [9:0]  raddr_a, raddr_b,
    output logic [9:0]  waddr_a, waddr_b,
    output logic        wen_a, wen_b
);
```

---

### 6. Polynomial Memory

#### `rtl/mem/poly_bram.sv`
**What**: Single dual-port 36Kb BRAM group configured as 1024 × 96-bit memory.

**Stores**: 8 ML-KEM coefficients per address (8 × 12 bits = 96 bits).

**Port A**: Read/write for UniPAM and control logic.
**Port B**: Read/write for hash/sampling pipeline and encoder/decoder.

**Parameterized**: Depth and width configurable. Infers Xilinx BRAM36 primitives.

#### `rtl/mem/poly_mem_bank.sv`
**What**: Instantiates 6 `poly_bram` groups + address decode + arbitration MUX.

**Memory map** (from the paper's Fig. 2):
| Bank | Purpose |
|---|---|
| RAM0 | Public matrix Â (largest, up to 4096 depth for ML-KEM-1024) |
| RAM1 | Secret vector **s** |
| RAM2 | Noise vector **e**, or ciphertext **u** |
| RAM3 | Public vector **t**, or intermediate |
| RAM4 | Intermediate computations |
| RAM5 | Output buffer |

**Arbitration**: Control unit selects which banks connect to UniPAM read/write ports vs. hash/sampling ports per algorithm phase.

---

### 7. Hash Module (SHA-3 / Keccak)

#### `rtl/hash/keccak_round.sv`
**What**: Single Keccak-f[1600] round permutation. Pure combinational logic implementing θ → ρ → π → χ → ι.

**I/O**: 1600-bit state in → 1600-bit state out + 64-bit round constant input.

**Resource cost**: ~1600 LUTs (mostly XOR trees for θ, plus AND-XOR for χ).

**Key detail**: ρ and π are FREE in hardware — they are just wire rearrangement, zero logic gates.

#### `rtl/hash/keccak_perm.sv`
**What**: Full 24-round Keccak-p permutation. Iterative architecture: one `keccak_round` instance looped 24 times.

**FSM**: `IDLE → ABSORB → PERMUTE (24 CCs) → SQUEEZE → PERMUTE → SQUEEZE → ...`

**Round constants**: 24 × 64-bit ROM (hardcoded array, trivial).

**Latency**: 24 CCs per permutation.

#### `rtl/hash/keccak_datapath.sv`
**What**: Complete Keccak datapath unit with padding, SIPO (serial-in-parallel-out), PISO (parallel-in-serial-out), and state register.

**Configurable bandwidth**: 
- HashCore 1: `w = 96 bits` (matches 96-bit internal bus)
- HashCore 2: `w = 64 bits` (GCD of bit-rates 1088 and 576)

**SIPO**: Accumulates incoming `w`-bit words into the 1600-bit state register during absorb phase.
**PISO**: Serializes the `r`-bit rate portion of the state into `w`-bit output words during squeeze phase.

**Padding**: Appends the SHA-3 domain separation byte + `10*1` padding per FIPS 202.

#### `rtl/hash/hashcore1.sv`
**What**: HashCore dedicated to SHAKE128 (XOF) for generating public matrix Â.

**Contains**: **Two** `keccak_datapath` instances running in parallel.

**Why dual**: Matrix Â has K² polynomials (9 for ML-KEM-768). Each polynomial needs ~3 Keccak permutations on average (81.27% acceptance rate). Dual datapaths cut this time in half → ~100 CCs per 2 polynomials.

**Interface**: Takes 32-byte seed ρ + 16-bit nonce as input. Outputs 96-bit pseudorandom words to the rejection sampler.

#### `rtl/hash/hashcore2.sv`
**What**: Configurable HashCore supporting SHA3-256, SHA3-512, and SHAKE256.

**Contains**: One `keccak_datapath` instance with configurable rate `r` and capacity `c`.

**Mode selection**: 2-bit control signal switches between:
| Mode | Function | Rate r | Used for |
|---|---|---|---|
| `2'b00` | SHAKE256 | 1088 | Secret/noise sampling, J function |
| `2'b01` | SHA3-256 | 1088 | H function in ML-KEM |
| `2'b10` | SHA3-512 | 576 | G function in ML-KEM |

**Interface**: 64-bit input/output bus. Takes seeds, messages, keys. Outputs hash digests and pseudorandom streams.

#### `rtl/hash/hash_module.sv`
**What**: Top-level wrapper instantiating `hashcore1` + `hashcore2` with shared control logic.

---

### 8. Sampling Unit

#### `rtl/sampling/rej_uniform.sv`
**What**: Rejection sampler for uniform distribution over [0, 3328]. Used for matrix Â generation.

**How**: Takes 16-bit pseudorandom values from SHAKE128. Splits into two 12-bit candidates (take bits [11:0] and bits [23:12]). Accepts if candidate < 3329, rejects otherwise.

**Acceptance rate**: 3329/4096 = 81.27%.

**Throughput**: Processes 96 bits per CC from HashCore 1 → extracts up to 8 candidate coefficients, accepts ~6.5 on average.

#### `rtl/sampling/cbd.sv` — Centered Binomial Distribution
**What**: Generates noise polynomials from the Centered Binomial Distribution CBD_η.

**How**: Takes pseudorandom bytes from SHAKE256. For CBD_η: takes 2η bits, counts ones in first η bits minus ones in second η bits.

**Modes**:
- CBD_2 (η=2): Takes 4 bits → output in [-2, 2]. Used for ML-KEM-512/768.
- CBD_3 (η=3): Takes 6 bits → output in [-3, 3]. Used for ML-KEM-1024 (η₁=2, η₂=2, but some params use η=3).

**Implementation**: Popcount (bit-count) using LUT-based adder trees. Very cheap in hardware.

#### `rtl/sampling/rej_a_sampler.sv`
**What**: Top-level sampler for matrix Â. Connects HashCore 1 → `rej_uniform` → polynomial memory.

**Controls**: Generates the proper SHAKE128 nonce pairs for each Â[i][j] element. Handles the expand-A procedure from FIPS 203.

#### `rtl/sampling/sampling_unit.sv`
**What**: Top-level wrapper for all sampling sub-modules with mode selection.

---

### 9. Compress / Decompress

#### `rtl/codec/compress.sv`
**What**: Hardware-friendly Compress_d function from the paper's Algorithm 2.

**Standard definition**: `Compress_d(x) = ⌈(2^d / q) · x⌋ mod 2^d`

**Hardware trick** (from the paper):
```
m = 10321339  (≈ 2³⁵ / 3329, precomputed constant)
t = m × x
result = (t >> (35 - d)) + t[34 - d]    // rounding via bit inspection
```

This avoids division by q entirely — just one multiplication by a constant + a shift + a rounding bit. The multiplication reuses the DSP block already in the BU's reduction unit.

**Modes**: `d` = 1, 4, 5, 10, 11 (depending on `du`, `dv` parameters per security level).

#### `rtl/codec/decompress.sv`
**What**: Hardware-friendly Decompress_d function.

**Hardware trick**:
```
t = q × y         // multiply by 3329
result = (t >> d) + t[d-1]    // shift + round
```

Again, one multiplication + one shift. No division.

---

### 10. Encoder / Decoder (Packing / Unpacking)

#### `rtl/codec/byte_encoder.sv`
**What**: Packs polynomial coefficients into byte strings for transmission.

**How**: Takes `d`-bit coefficients and serializes them into 8-bit bytes. Handles bit-packing across byte boundaries using shift registers.

**Modes**: Configurable `d` (1, 4, 5, 10, 11, 12) for different vectors (t, u, v, s, etc.).

**Bus interface**: 64-bit output (8 bytes per CC) for AXI compatibility.

#### `rtl/codec/byte_decoder.sv`
**What**: Unpacks byte strings back into polynomial coefficients.

**Inverse of encoder**: Takes 8-bit bytes, extracts `d`-bit coefficients using barrel shifter / shift register.

#### `rtl/codec/codec_unit.sv`
**What**: Top-level wrapper combining encoder + decoder with mode selection.

---

### 11. Control Unit

#### `rtl/ctrl/kyber_fsm.sv`
**What**: Master finite state machine orchestrating the entire accelerator.

**Inputs**: `mode` (KeyGen / Encap / Decap), `sec_lvl` (512 / 768 / 1024), `start`, data from PS.

**Outputs**: Control signals to all sub-modules (UniPAM mode, hash mode, memory bank select, sampler enable, encoder/decoder enable).

**FSM structure**: Hierarchical — top-level FSM selects algorithm, sub-FSMs handle each algorithm's phases.

**KeyGen FSM** (from Fig. 5):
```
IDLE → GEN_SEEDS → SAMPLE_A → SAMPLE_S_E → NTT_S_E → CWM_AS → ADD_E → 
ENCODE_EK_DK → HASH_EK → PACK_DK → DONE
```

**Encap FSM** (from Fig. 6a):
```
IDLE → PARSE_EK → HASH_MSG → SAMPLE_Y_E1_E2 → NTT_Y → CWM_ATY → 
INTT_U → ADD_E1 → COMPRESS_U → CWM_TY → ADD_E2_MSG → COMPRESS_V → 
ENCODE_CT → OUTPUT_K → DONE
```

**Decap FSM** (from Fig. 6b):
```
IDLE → PARSE_DK_CT → DECODE_CT → NTT_U → CWM_SU → INTT → SUB_V → 
DECOMPRESS → DECODE_MSG → RE_ENCRYPT → COMPARE_CT → OUTPUT_K → DONE
```

**SCA countermeasure**: The FSM schedules sensitive operations (secret key handling) to overlap with hash/sampling operations, injecting computational noise to resist power/EM analysis.

#### `rtl/ctrl/addr_gen.sv`
**What**: Address generator for polynomial memory access patterns.

**Generates**: Read/write addresses for NTT butterfly access, sequential access for add/sub, strided access for CWM, and bank-switching addresses.

**Conflict-free**: Guarantees no bank conflicts during pipelined NTT by following the folded pipeline access pattern from Algorithm 1.

---

### 12. AXI Interface

#### `rtl/axi/axi_lite_slave.sv`
**What**: AXI4-Lite slave for PS ↔ PL control/status register access.

**Register map**:
| Offset | Name | R/W | Description |
|---|---|---|---|
| `0x00` | CTRL | W | `[1:0]` mode (KeyGen/Encap/Decap), `[3:2]` sec_lvl, `[4]` start |
| `0x04` | STATUS | R | `[0]` busy, `[1]` done, `[2]` error |
| `0x08` | SEED_ADDR | W | DMA base address for input seed/message |
| `0x0C` | KEY_ADDR | W | DMA base address for key output |
| `0x10` | CT_ADDR | W | DMA base address for ciphertext |
| `0x14` | SS_ADDR | W | DMA base address for shared secret |
| `0x18` | CYCLE_CNT | R | Performance counter (clock cycles elapsed) |

#### `rtl/axi/axi_stream_rx.sv`
**What**: AXI4-Stream receiver. Accepts incoming byte streams (seeds, messages, keys, ciphertexts) from DMA and writes them into polynomial memory or hash module.

**Data width**: 64 bits (8 bytes per beat), matching the paper's packing interface.

#### `rtl/axi/axi_stream_tx.sv`
**What**: AXI4-Stream transmitter. Reads output data (keys, ciphertexts, shared secrets) from encoder and sends to DMA.

---

### 13. Top-Level Integration

#### `rtl/top/kyber_top.sv`
**What**: Top-level module instantiating everything and wiring it together.

**Instantiates**: `kyber_fsm`, `unipam`, `poly_mem_bank`, `hash_module`, `sampling_unit`, `codec_unit`, `compress`/`decompress`, `axi_lite_slave`, `axi_stream_rx`, `axi_stream_tx`.

**Clock**: Single clock domain, target 300 MHz on Zynq UltraScale+.

**Reset**: Synchronous active-high reset.

---

### 14. Testbenches

#### `tb/tb_mod_arith.sv`
Tests `mod_add`, `mod_sub`, `mod_mul` exhaustively for small ranges, random for full range. Compares against Python golden model.

#### `tb/tb_butterfly.sv`
Tests both Type-A and Type-B BUs in all 4 modes. Verifies NTT roundtrip: `INTT(NTT(poly)) == poly`.

#### `tb/tb_ntt_pipeline.sv`
Tests a single PolyArith chain: loads a polynomial, runs NTT, checks against Python golden NTT output. Tests INTT. Tests NTT→INTT roundtrip.

#### `tb/tb_unipam.sv`
Tests the full UniPAM: NTT, INTT, CWM (Karatsuba), add, sub. Verifies CWM against school-book polynomial multiplication.

#### `tb/tb_keccak.sv`
Tests Keccak permutation against NIST test vectors. Tests SHAKE128, SHAKE256, SHA3-256, SHA3-512 against known-answer tests.

#### `tb/tb_sampling.sv`
Tests rejection sampling and CBD against Python reference. Verifies matrix Â generation matches reference implementation.

#### `tb/tb_compress.sv`
Tests compress/decompress for all d values. Verifies `Decompress(Compress(x)) ≈ x`.

#### `tb/tb_kyber_kem.sv`
End-to-end testbench. Runs full KeyGen → Encap → Decap. Verifies shared secrets match. Uses NIST CAVP test vectors for validation.

---

### 15. Python Golden Models & Scripts

#### `sw/golden/kyber_ref.py`
Complete pure-Python ML-KEM reference implementation (KeyGen, Encap, Decap) for generating test vectors and validating RTL outputs.

#### `sw/golden/gen_twiddles.py`
Generates twiddle factor hex files in pipeline access order for the folded NTT architecture.

#### `sw/golden/gen_test_vectors.py`
Generates random polynomial test inputs, expected NTT/INTT outputs, expected CWM outputs, and NIST KAT vectors in hex format for `$readmemh`.

#### `sw/golden/ntt_golden.py`
Standalone NTT/INTT reference with the exact Kyber negacyclic NTT structure (128-point, not 256-point).

---

### 16. PYNQ Software

#### `sw/pynq/kyber_driver.py`
Python driver class for the FPGA overlay. Handles DMA transfers, register configuration, and high-level API (keygen/encap/decap).

#### `sw/pynq/kyber_demo.ipynb`
Jupyter notebook demonstrating end-to-end KEM, timing comparison vs ARM-only, resource utilization report.

---

## Final File Tree

```
PQC/
├── rtl/
│   ├── pkg/
│   │   └── kyber_pkg.sv                    ← Global constants & types
│   ├── arith/
│   │   ├── mod_add.sv                      ← Modular adder
│   │   ├── mod_sub.sv                      ← Modular subtractor
│   │   ├── mod_mul.sv                      ← Modular multiplier (MUX-based reduction)
│   │   ├── mod_red.sv                      ← Standalone modular reduction
│   │   └── half_mod.sv                     ← Divide-by-2 mod q
│   ├── ntt/
│   │   ├── butterfly_a.sv                  ← Type-A BU (4 modes)
│   │   ├── butterfly_b.sv                  ← Type-B BU (CWM completion)
│   │   ├── commutator.sv                   ← Data reordering between BU stages
│   │   ├── twiddle_rom.sv                  ← Precomputed twiddle factor BRAM
│   │   ├── poly_arith.sv                   ← Single PolyArith chain (4 BUs + 3 commutators)
│   │   └── unipam.sv                       ← Dual PolyArith + CWM interconnect
│   ├── hash/
│   │   ├── keccak_round.sv                 ← Single Keccak-f[1600] round (θρπχι)
│   │   ├── keccak_perm.sv                  ← 24-round iterative permutation
│   │   ├── keccak_datapath.sv              ← Datapath with padding, SIPO, PISO
│   │   ├── hashcore1.sv                    ← SHAKE128, dual Keccak (matrix Â)
│   │   ├── hashcore2.sv                    ← Configurable SHA3-256/512, SHAKE256
│   │   └── hash_module.sv                  ← Top-level hash wrapper
│   ├── sampling/
│   │   ├── rej_uniform.sv                  ← Rejection sampler (uniform [0, q-1])
│   │   ├── cbd.sv                          ← Centered Binomial Distribution
│   │   ├── rej_a_sampler.sv                ← Matrix Â expansion controller
│   │   └── sampling_unit.sv                ← Top-level sampler wrapper
│   ├── codec/
│   │   ├── compress.sv                     ← Hardware-friendly Compress_d
│   │   ├── decompress.sv                   ← Hardware-friendly Decompress_d
│   │   ├── byte_encoder.sv                 ← Coefficient → byte packing
│   │   ├── byte_decoder.sv                 ← Byte → coefficient unpacking
│   │   └── codec_unit.sv                   ← Encoder/decoder wrapper
│   ├── mem/
│   │   ├── poly_bram.sv                    ← Single 1024×96 dual-port BRAM
│   │   └── poly_mem_bank.sv                ← 6-bank memory + arbitration
│   ├── ctrl/
│   │   ├── kyber_fsm.sv                    ← Master control FSM
│   │   └── addr_gen.sv                     ← Conflict-free address generator
│   ├── axi/
│   │   ├── axi_lite_slave.sv               ← Control/status registers
│   │   ├── axi_stream_rx.sv                ← DMA input receiver
│   │   └── axi_stream_tx.sv                ← DMA output transmitter
│   └── top/
│       └── kyber_top.sv                    ← Top-level integration
├── tb/
│   ├── tb_mod_arith.sv
│   ├── tb_butterfly.sv
│   ├── tb_ntt_pipeline.sv
│   ├── tb_unipam.sv
│   ├── tb_keccak.sv
│   ├── tb_sampling.sv
│   ├── tb_compress.sv
│   └── tb_kyber_kem.sv
├── sw/
│   ├── golden/
│   │   ├── kyber_ref.py
│   │   ├── gen_twiddles.py
│   │   ├── gen_test_vectors.py
│   │   └── ntt_golden.py
│   └── pynq/
│       ├── kyber_driver.py
│       └── kyber_demo.ipynb
├── sim/
│   └── data/
│       ├── twiddles_ntt.hex
│       ├── twiddles_intt.hex
│       ├── twiddles_cwm.hex
│       ├── poly_test_*.hex
│       └── nist_kat_*.hex
├── docs/
│   ├── architecture.md
│   └── timing_schedule.md
├── scripts/
│   └── run_sim.ps1
└── README.md
```

> **Total**: 37 RTL files, 8 testbenches, 4 Python scripts, 2 PYNQ files = **51 files**

---

## Build Order (Dependency Chain)

```mermaid
flowchart LR
    A["1. kyber_pkg"] --> B["2. mod_add\nmod_sub\nmod_red"]
    B --> C["3. mod_mul\nhalf_mod"]
    C --> D["4. butterfly_a\nbutterfly_b"]
    D --> E["5. commutator\ntwiddle_rom"]
    E --> F["6. poly_arith"]
    F --> G["7. unipam"]
    H["8. keccak_round"] --> I["9. keccak_perm"]
    I --> J["10. keccak_datapath"]
    J --> K["11. hashcore1\nhashcore2"]
    K --> L["12. hash_module"]
    L --> M["13. sampling_unit"]
    N["14. compress\ndecompress"] --> O["15. codec_unit"]
    P["16. poly_bram"] --> Q["17. poly_mem_bank"]
    G --> R["18. kyber_fsm\naddr_gen"]
    M --> R
    O --> R
    Q --> R
    R --> S["19. kyber_top"]
    S --> T["20. AXI wrappers"]
```

> [!TIP]
> **Start at step 1 (kyber_pkg) and work left to right.** Each node can be independently tested before moving to the next. You already have drafts of steps 2–3.
