# ML-KEM accelerator implementation plan

## Deliverable and baseline

Ship a reproducible Zynq overlay that performs complete ML-KEM-512, ML-KEM-768 and ML-KEM-1024 key generation, encapsulation and decapsulation in programmable logic. The host supplies entropy, buffers and command orchestration. The hardware owns SHA-3/SHAKE, sampling, polynomial arithmetic, encoding, re-encryption and shared-secret selection. Bring up 768 first. The demonstration is two independent endpoints deriving the same 32-byte secret with one endpoint on the FPGA. A second demonstration changes a ciphertext byte and checks the FPGA's rejection result against the oracle.

Use PYNQ-Z2 / xc7z020clg400-1 at a proposed 100 MHz as the first build profile. Confirm the actual board before generating pins, clocks or a board overlay. Keep the core independent of the Vivado block design. A faster part can be a second build target after the first has timing reports. Record the tool version, board files and clock constraints with each measured result.

At handoff, the working tree has five combinational arithmetic primitives, a parameter package and an Icarus bench. This revision fixes static random operands, makes arithmetic failures return nonzero and corrects the package residues for bits 16 and 20. The arithmetic run passed nine corner cases and 5,000 random draws. The new deterministic Python oracle passes the pinned external vectors below. The NTT, full hardware KEM, AXI subsystem and overlay are future milestones. Preserve the local file moves when preparing a commit.

## Sources and design decisions

| Evidence | Decision to implement and test |
|---|---|
| [NIST FIPS 203 and errata notice](https://csrc.nist.gov/pubs/fips/203/final) | Use final ML-KEM byte formats, input checks and internal functions. Record which published errata apply at release. Use the internal deterministic interface for reproducibility. |
| [NIST FIPS 202](https://csrc.nist.gov/pubs/fips/202/final) | Share one Keccak-f[1600] permutation across four sponge modes. Test padding and continued squeezing separately. |
| [KiD hardware design study](https://arxiv.org/abs/2311.04581) | Its configurable butterfly count and conflict-free banking motivate a one-lane baseline and a four-lane candidate. Validate each proposed memory schedule against real port counts before synthesizing. |
| [Ricci et al., Towards CRYSTALS-Kyber VHDL Implementation](https://www.scitepress.org/PublishedPapers/2021/105804/) | The paper studies both NTT and Keccak. Instrument both engines and measure whole operations before allocating resources to a second hash core. |
| [High-performance area-efficient polynomial ring processor](https://www.sciencedirect.com/science/article/pii/S016792602100002X) | Its paired-column storage motivates benchmarking coefficient layout alongside arithmetic. Keep all memory moves in the measured cycle count. |
| [NIST ACVP sample release, pinned revision](https://github.com/usnistgov/ACVP-Server/tree/975de31eb83d87039ec88934fdc47d8c312b892d/gen-val/json-files) | Freeze external expected bytes for all three parameter sets. Historical Kyber vectors and published NTT timings serve different purposes from final ML-KEM conformance. |

## Reproduce the starting point

Run in PowerShell from the project root with Python 3.10+ and Icarus Verilog. Download the two internal projections to temporary storage. Each contains synthetic test secrets and expected responses.

```powershell
$rev = '975de31eb83d87039ec88934fdc47d8c312b892d'
$base = "https://raw.githubusercontent.com/usnistgov/ACVP-Server/$rev/gen-val/json-files"
$vectors = foreach ($d in 'ML-KEM-keyGen-FIPS203','ML-KEM-encapDecap-FIPS203') {
    $file = Join-Path $env:TEMP "$d.json"
    Invoke-WebRequest -UseBasicParsing "$base/$d/internalProjection.json" -OutFile $file
    $file
}
python verification/check_acvp.py @vectors
$sim = Join-Path $env:TEMP 'mlkem-arith.vvp'
iverilog -g2012 -s tb_mod_arith -o $sim rtl/pkg/kyber_pkg.sv (Get-ChildItem rtl/arith/*.sv).FullName tb/tb_mod_arith.sv
if ($LASTEXITCODE -eq 0) { vvp $sim }
```

Expected oracle totals are 75 keygen, 75 encapsulation, 30 decapsulation and 30 each for the two key checks. Keep the expected ACVP bytes independent of the RTL. Use verification/mlkem.py to generate intermediate arrays and locate the first divergence. Its variable-time Python routines are simulation tools.

## Interfaces to freeze before parallelizing hardware

| Set | k | eta1 / eta2 | du / dv | ek bytes | dk bytes | ciphertext bytes |
|---|---:|---:|---:|---:|---:|---:|
| 512 | 2 | 3 / 2 | 10 / 4 | 800 | 1632 | 768 |
| 768 | 3 | 2 / 2 | 10 / 4 | 1184 | 2400 | 1088 |
| 1024 | 4 | 2 / 2 | 11 / 5 | 1568 | 3168 | 1568 |

Internal polynomial SRAM stores 256 unsigned canonical residues per slot, each 12 bits. Give every micro-operation explicit source slots, destination slot, input/output domain (coefficient or NTT), and completion. Use ordinary residues in both domains. Existing mod_mul returns ab/R. Encode twiddles as wR for twiddle products. For two data operands use ordinary modular reduction of the full product, or prove an equivalent Montgomery conversion. Keep ROM generation reproducible from 17, seven-bit reversal and q. An eight-coefficient word in the existing package is an internal packing option.

Use a synchronous command interface with valid/ready and one response per accepted command. Keep payload and last stable during backpressure. First implementation has one KEM job in flight, on-chip polynomial scratch, one Keccak state and a scheduler. Expose a 64-bit AXI stream at the DMA boundary, byte zero in the least significant lane, contiguous TKEEP, TLAST once per frame. Keep command register access on AXI4-Lite. Buffer an input frame or explicitly defend against a partial transfer before any result becomes visible.

Proposed driver ABI v1 uses one input frame and one output frame per operation. KeyGen takes d || z and returns ek || dk. Encaps takes ek || m and returns ct || shared_secret. Decaps takes dk || ct and returns shared_secret. The driver obtains fresh independent 32-byte inputs d,z or m from the OS CSPRNG and exposes deterministic injection only through its test interface. The board is a trusted-host prototype because the host provides entropy and transfers keys.

## Implementation tickets for Sol

Work in order through S8. S3 and S4 can be developed independently once the test runner exists. Build S9 from the verified scalar design. Each ticket finishes with runnable commands and a named pass/fail criterion.

### S1. Arithmetic regression and vector tooling

Keep the repaired bench. Add a single regression entry point that compiles in dependency order into a temporary build directory, propagates compile and simulation failures, and prints the seed and first mismatch. Extend the reducer bench to drive independent 24-bit inputs including single-bit patterns, nibble boundaries and maximum input. Exhaustively test half_mod over 0..3328 and compare the add/sub/multiply implementations to independent integer identities. A formal combinational proof or exhaustive offline sweep covers canonical operand pairs. Check package residues against modular exponentiation. Save small deterministic stage vectors with generator version and regenerate on demand. Gate on clean exit and demonstrate that a deliberately corrupted expected value in a temporary fixture makes the runner fail.

### S2. Scalar polynomial engine

Implement rtl/poly with a synchronous coefficient RAM wrapper, twiddle ROM, butterfly datapath, seven-stage sequencer and quadratic base multiplier. Start with separate source and destination memories at each stage, swapping their roles after the final write retires. Forward widths are 128 down to 2, with one twiddle per group in increasing table order starting at 1. The forward pair is (a+wb,a-wb). Inverse widths are 2 up to 128, twiddles run backward from 127, and the inverse pair is (a+b,w(b-a)). Apply 3303 once after the last stage. Reduce both outputs modulo 3329. Count accepted work and retire the matching write address with each pipeline result. Read synchronous RAM latency explicitly.

For pair i in 0..127 use gamma = 17^(2*BitRev7(i)+1) mod q. For pairs (a,b) and (c,d) return (ac+gamma*bd, ad+bc). Include polynomial add, subtract and accumulation into a destination slot. Gate on every stage matching an ordinary-residue trace, forward/inverse round trips and end-to-end products matching independent schoolbook multiplication modulo X^256+1. Include impulses at indices 0,1,255, all q-1, zero and seeded random pairs. The x^255 times x result must be -1 at index zero. This catches sign and layout errors that round trips conceal.

### S3. Hash engine and samplers

Implement rtl/hash and rtl/sample. Start with one Keccak round per cycle, 24 rounds per permutation. Build byte-stream absorb/finalize/squeeze on top, with SHA3-256, SHA3-512, SHAKE128 and SHAKE256. Specify lane endian order, suffix 0x06 or 0x1f, and the final rate-byte high bit. Compare to Python hashlib for empty input, rate-1, rate, rate+1 and multi-block messages and outputs. Stall both ports randomly and resume. Test two jobs back to back across different sponge rates.

SampleNTT absorbs rho || column || row, parses two little-endian 12-bit candidates per three bytes and accepts values below q until 256 are stored. Preserve squeeze position across refills. The noise PRF absorbs seed || one-byte nonce and squeezes 64*eta bytes into CBD eta=2 or 3. Test a forced long rejection stream, nonce order, transpose order, byte boundaries and exactly 256 coefficients. Gates are exact array agreement with the oracle and no dropped bytes under stalls.

### S4. Codecs and key checks

Build a streaming bit reservoir for widths 1,4,5,10,11,12 and unsigned exact compress/decompress. Exhaustively compare every legal input at every width to integer formulas in the oracle. Round-trip fixtures must also match external bytes because a serializer and parser can share the same endian mistake. For encapsulation reject an incorrectly sized ek or a raw 12-bit public coefficient >=q before reducing it. For decapsulation check dk size, ciphertext size and the specified embedded public-key hash. A correctly sized altered ciphertext follows implicit rejection in S6. Exercise split words and final partial AXI beats in the wrapper.

### S5. K-PKE controller and scratch allocation

Implement FIPS 203 K-PKE.KeyGen, Encrypt and Decrypt as sequences of calls to the existing engines. For KeyGen hash d || byte(k), expand s and e with the specified nonces, transform, accumulate matrix rows and serialize. For Encrypt expand r,e1,e2, multiply with the transposed matrix and public vector, inverse transform, add noise and message, compress and encode. For Decrypt decompress, transform u, compute v minus the inverse-transformed dot product, and recover 32 bytes. Sample matrix entries directly in NTT representation. Keep row/column and byte/coeff counters separate.

Before coding the FSM, create a slot-lifetime table for k=4. Allocate s or r vector, one active public matrix entry, an accumulator, temporary transform buffers and live output slots. Stream public matrix entries row by row. Give dual-port RAM explicit ownership for every cycle. Assert exclusive writes and read-after-produce ordering. Gate on exact intermediate bytes and arrays for all parameter sets, including deterministic K-PKE decrypt/encrypt recovery over multiple seeds.

### S6. Complete KEM controller

Implement deterministic wrappers with d,z,m inputs. Pack dk as dkPKE || ek || H(ek) || z. Encaps derives candidate key and coins from G(m || H(ek)). Decaps decrypts, derives the candidate, computes J(z || ct), re-encrypts, compares every ciphertext byte and selects the 32-byte result with a mask. Generate fallback for every well-formed decapsulation. Provide no equality flag or early-exit path to software. Gate public input-format errors separately. Clear secret scratch, Keccak state, residual stream bytes and temporary candidate keys after completion and on abort/reset before accepting a new job. Retain the authorized output only for its defined transfer.

Replay the same 240 external cases through RTL, covering key checks as explicit verification entry points. Compare output bytes directly to NIST files. Compare completion cycles and observable memory/control traces for valid and modified same-length ciphertexts under matched I/O stalls and the same dk. SampleNTT refill latency depends on the public matrix seed, so isolate public variation when measuring the rejection path. Document the trust boundary and any remaining leakage from the unmasked datapath.

### S7. AXI shell and host driver

Proposed 32-bit register map: 0x00 VERSION (RO), 0x04 CONFIG (op and set), 0x08 COMMAND (start/abort write pulses), 0x0c STATUS (busy, done, format error), 0x10 IRQ_STATUS (write-one-to-clear), 0x14 IRQ_ENABLE, 0x18/0x1c last job cycles low/high. Freeze field positions in one register specification consumed by RTL tests and Python. Latch configuration on accept. Make outputs stable until consumed. Define start-while-busy, invalid op, early/late TLAST, unexpected TKEEP and recovery from DMA timeout. Capture cycle counts atomically. An invalid ciphertext comparison is never a STATUS bit.

Provide a vendor-independent simulation transport and a PYNQ transport with the same API. On hardware allocate coherent DMA buffers or use explicit flush/invalidate, arm receive before send, enforce lengths, time out cleanly, scrub buffers after copying authorized results. Lock around a complete device transaction. Gate on randomized backpressure, malformed frames followed by a successful next command, reset during each engine state, and byte-exact end-to-end tests over the stream boundary.

### S8. Board release

Script Vivado project creation, PS clock/reset, AXI interconnect, simple DMA, interrupt wiring, address assignment, XDC, synthesis, implementation and bitstream/HWH export. Capture exact part, tool version, utilization, unconstrained paths and worst setup/hold slack. First gate is a fully constrained 100 MHz routed design meeting setup and hold. If it misses timing, locate the failing path and record the achieved constraint before revising the target. On hardware repeat known-answer vectors, run 1,000 mixed jobs with host-reference checks, and perform an interop demo in both directions with an independent final-FIPS implementation. Publish reproducible build steps and measured latency distributions, including host/DMA overhead. If Vivado or the board is unavailable, label each missing result explicitly and ship the simulation release first.

### S9. Four-lane and overlapped high-throughput variant

Parameterize butterfly lanes at elaboration for 1, 2 and 4. Each four-lane issue consumes eight coefficients and eventually writes eight. Generate a schedule per width, grouping disjoint pairs and choosing bank/row for each stage. Write a Python checker that enumerates all seven stages in each direction, checks unique coverage of all 256 indices, and counts per-bank read/write demand including writeback delay. Use a stage-specific permutation between ping-pong banks if necessary. Export the checked schedule to RTL and compare RTL issue traces with it. Delay bank, row, twiddle and valid together. Test all variants against identical S2/S6 fixtures.

Each transform needs 896 butterflies. At four lanes the arithmetic issue floor is 224 cycles, excluding loads, drain, stage transitions and normalization. Set an initial goal of <=300 cycles from resident-input command acceptance to resident-output completion at 100 MHz. Report cold-input latency separately. Measure baseline against four lanes on the same part and clock. If hash/sampling dominates, add a FIFO for one generated public matrix entry and overlap SHAKE of the next entry with the current dot product. Assign explicit producer/consumer ownership and verify that a stalled consumer cannot overwrite coefficients. Try a second Keccak instance only after counters show contention. Measure KeyGen, Encaps and Decaps individually at k=3, plus resource deltas, before selecting a default build.

## Performance evidence and final handoff

For each build report lane count, achieved clock, cycles, microseconds, jobs/s, LUT, FF, DSP and BRAM. Record resident NTT, resident polynomial product, whole KEM, and host wall time separately. For batch throughput count completed jobs over the measured interval after stating warm-up policy. Compare CPU and FPGA with the same operation, parameter set, input checking and data-transfer boundary. Stamp results as simulated, post-route or board-measured. Publish raw measurements and a reproducible summary. Phase-level counters belong in the benchmark build and must expose only aggregate timings appropriate to the trusted host.

The release checklist is the oracle suite, scalar and accelerated RTL regressions, stream/driver tests, routed reports, board interoperability, and a table of measured tradeoffs. Functional tests establish agreement on the tested cases. Physical side-channel resistance and FIPS module validation require separate evidence. Keep these claims explicit in the README.

## Scalar RTL checkpoint

Run `python verification/run_rtl.py` for the deterministic arithmetic and polynomial regression. Use `--seed 204` for a second fixture set and `--exhaustive` to add all 11,082,241 canonical operand pairs. The runner verifies the Montgomery twiddle ROM against the formula and generates temporary fixtures from the verification oracle and independent negacyclic schoolbook convolution. The intentional failure check `python verification/run_rtl.py --corrupt` returns nonzero at case 0, coefficient 0, where the expected value was changed from 3328 to 0. The NIST suite in the reproduction section still exercises the Python oracle.

The default run and `python verification/run_rtl.py --seed 204 --exhaustive` both passed in Icarus. The exhaustive run covered 11,087,250 arithmetic vectors including the seeded and directed checks, plus 3,329 independent half-mod checks and 5,049 reducer inputs. The NIST replay passed all 240 cases.

`poly_scalar` accepts a command when `cmd_ready && cmd_valid` and emits a one-clock `done` pulse. Drive the host port while idle to write all 256 coefficients of the left operand and, for a binary operation, all 256 of the right operand. A left read returns `host_read_valid` and the coefficient after the accepting edge. Results replace the active left polynomial. The right bank retains the loaded operand across commands. For a dot product, schedule an explicit polynomial add with the accumulator as the right operand after each base multiply. The K-PKE scheduler will own the multi-polynomial scratch allocation and transfers.

The tested implementation uses one pair per two cycles with synchronous reads and ping-pong stage writes. Simulation from command acceptance to done measures 1,792 clocks for NTT, 2,048 for inverse NTT including normalization, 256 for base multiplication, and 512 each for polynomial addition and subtraction. The test checks every intermediate butterfly output across all seven stages in each direction for 11 polynomial pairs per seed, including the negative wraparound of x^255 times x. These counts exclude loading and reading coefficients. FPGA timing and RAM inference still require synthesis and implementation.

## Hash, sampler, codec and key-check checkpoint

The Icarus regression exercises SHA3-256, SHA3-512, SHAKE128 and SHAKE256 against Python hashlib, including empty input, absorb-rate boundaries, multi-block input and continued squeezing. It compares SampleNTT, CBD eta=2 and CBD eta=3 against the Python arrays. A separate parser fixture forces 672 consecutive bytes of rejected candidates before supplying 256 valid coefficients. The codec tests exercise all six supported widths and compare packed bytes and decoded coefficients against independently generated fixtures. The quantizer test sweeps all legal inputs for Compress and Decompress at widths 1, 4, 5, 10 and 11. The benches check that output bytes, coefficients and final markers stay stable under randomized stalls.

To add the 60 NIST RTL key checks to the default regression, use the same pinned EncapDecap projection downloaded above.

```powershell
python verification/run_rtl.py --acvp "$env:TEMP/ML-KEM-encapDecap-FIPS203.json"
```

The stream interfaces accept a job on start and ready. Drive byte zero first. For the sponge, transfer all requested input bytes using in_valid/in_ready, then transfer finish using finish/finish_ready. SHA-3 selects its fixed output length. SHAKE uses output_bytes for a finite request or continuous for an open-ended request. The sampler cancels its open-ended request and clears the sponge after accepting coefficient 255. The codec consumes exactly one polynomial and uses width 12 for byte encoding/decoding of uncompressed residues. Formats with width below 12 use integer quantization. The key checker consumes the complete declared key, rejects invalid lengths before accepting bytes and optionally checks ciphertext length during decapsulation setup. Public key range checking examines raw encoded coefficients before the 12-bit decode can reduce them.

The standalone sampler and key checker each wrap the same sponge module for verification. The K-PKE/KEM integration should schedule their absorb and squeeze traffic with the other hash jobs on the shared core. The AXI shell owns declared-length versus received-length checks and frame aborts. FPGA timing, area and physical behavior remain unmeasured.

## S5 checkpoint: deterministic K-PKE KeyGen

`kpke_keygen` accepts a 32-byte `d` and a parameter set on start and ready. Byte zero is in bits 7:0 of `d`. The output stream sends ByteEncode12 of the secret NTT vector first with `out_secret` asserted, then the public NTT vector followed by rho. The last byte of rho carries `out_last`. Completion follows a 1,024-cycle scrub of controller scratch. The reserved parameter code returns a format error without a stream. This internal interface emits dkPKE, which S6 will package with ek, H(ek) and z.

One sponge computes G(d || byte(k)), then services the matrix and CBD samplers through the same client interface used in the standalone sampler. Matrix entries are generated directly in the NTT domain and consumed one at a time. The scalar engine alternates through multiply and add commands, with the first product in each row initializing the accumulator.

| KeyGen storage at k=4 | Lifetime and owner |
|---|---|
| 4 × 256 canonical residues for the secret NTT vector | Written during dkPKE serialization, read for each row's four products, cleared by controller scrub. |
| 256 canonical residues for the row accumulator | First product initializes the row. Later products update it through the scalar add path. The row's error polynomial consumes it before public serialization. |
| Two 256-coefficient active/ping-pong scalar banks | Hold the current noise transform, active secret copy, product or sum. The scalar engine owns both ports while executing. The controller accesses the host port between commands. |
| One 256-coefficient scalar right operand bank | Holds the current sampled matrix entry or a copy of the accumulator. Reloaded before each product or add. |
| d, rho, sigma and codec lanes | d is cleared after absorb. rho and sigma remain through the last public byte. The codec streams with backpressure and needs no frame buffer. |

KeyGen clears its controller scratch and seeds. The KEM checkpoint below also clears the scalar banks and read latches. Encrypt holds up to four transformed r polynomials and four public t polynomials. It consumes one matrix column at a time, serializes each u polynomial as it completes and reuses the accumulator for v. Decrypt streams decoded u one polynomial at a time and reuses its accumulator for the dot product with the stored secret vector.

To test with one NIST case per parameter set using the pinned KeyGen projection above:

```powershell
python verification/run_rtl.py --keygen-only --keygen-acvp "$env:TEMP/ML-KEM-keyGen-FIPS203.json"
```

The full regression passed with the first NIST case for each set. A second KeyGen run with `--keygen-cases 2` passed six NIST cases in total, comparing 1,568, 2,336 and 3,104 bytes per case respectively. Across the NIST runs ML-KEM-768 took 43,461 to 43,516 simulated clocks with seeded output stalls and the final scrub. A separate run with seed 204 matched three Python-generated vectors. The bench also checks rejection of a reserved parameter code and reset during an active command.

## S5 checkpoint: K-PKE Decrypt

`kpke_decrypt` accepts the parameter set, then consumes `dkPKE || ciphertext` through a byte-wide ready/valid port. The controller decodes the secret NTT vector into four 256-coefficient slots at maximum rank. It decompresses and transforms one ciphertext u polynomial at a time, multiplies it by the corresponding secret polynomial, and accumulates the sum. Once the inverse transform completes, it subtracts the product from v and reuses the accumulator scratch for message coefficients. A width-1 codec emits the resulting 32 bytes. Output last marks byte 31. Completion follows controller scratch clearing. S6 owns key and ciphertext framing, shared engine arbitration, full scratch clearing and implicit rejection.

```powershell
python verification/run_rtl.py --decrypt-only --decrypt-acvp "$env:TEMP/ML-KEM-encapDecap-FIPS203.json"
```

The command compares the recovered message with the original m from two NIST encapsulation cases per parameter set. The default Decrypt suite also exercises all-zero, all-one and seeded messages, and checks the K-PKE result on arbitrary same-length ciphertexts against Python.

## S5 checkpoint: K-PKE Encrypt

`kpke_encrypt` takes the 32-byte message and coins in the command and streams in ek. It samples r, computes the columns for u, computes the public-vector product for v, adds the specified errors and compresses the ciphertext. Its bench checks six NIST ciphertexts and nine Python-generated ciphertexts, including seeded input and output stalls. Use `--encrypt-only --encrypt-acvp` with the pinned EncapDecap projection to reproduce the external-vector run.

## S6 checkpoint: integrated ML-KEM

`mlkem_core` implements all three operations and frame lengths. KeyGen emits ek and the complete dk. Decapsulation checks the embedded ek hash, decrypts, computes both candidate and fallback secrets, re-encrypts and compares the entire ciphertext before masking the output. The core reports frame and key format errors through the command status. Ciphertext mismatch for a well-formed frame selects the fallback secret. The production AXI interface exposes no mismatch bit.

The functional baseline instantiates separate K-PKE datapaths and serially activates them, with an additional sponge for the KEM hash operations. The controller clears frame buffers and secret registers, and the K-PKE controllers clear their scratch arrays, scalar RAM and RAM read latches on completion or reset. A routed build will determine which engine-sharing and memory changes are needed to fit the board profile. The RTL timing test compares selected control and handshake signals for valid and modified ciphertexts under identical stalls with the same key. Physical side-channel behavior remains unmeasured.

```powershell
python verification/run_rtl.py --kem-only --kem-full-acvp --keygen-acvp "$env:TEMP/ML-KEM-keyGen-FIPS203.json" --acvp "$env:TEMP/ML-KEM-encapDecap-FIPS203.json"
```

Add `--kem-level 512`, `768` or `1024` to split the full replay by parameter set. All three splits passed in Icarus, covering 75 external KeyGen cases, 75 encapsulations and 30 decapsulations, plus 15 locally generated timing and error cases. The separate key-check RTL suite consumes all 60 NIST checks through `--acvp` in the default regression. Sample byte-stream command measurements with deterministic stalls were 57,420 cycles for ML-KEM-768 KeyGen, 59,799 for encapsulation and 77,438 for decapsulation. The matched modified ciphertext also took 77,438 clocks, including cleanup.

## S7 and S8 checkpoint: AXI and board bring-up

`mlkem_axi` implements AXI4-Lite registers and a 64-bit little-endian AXI stream. CONFIG uses bits 1:0 for operation, 3:2 for parameter-set code and 28:16 for input bytes. STATUS uses bits 0, 1 and 2 for busy, done and format error. COMMAND uses bit 0 for start and bit 1 for abort. IRQ status is write-one-to-clear. Reading the cycle counter low word snapshots the high word. The wrapper rejects invalid TKEEP and TLAST and aborts the core before admitting another command. The AXI test checks independent write-address/write-data ordering, byte strobes, busy-start rejection, abort recovery and byte-exact output for all three operations. It holds the final beat under backpressure past core completion to verify notification ordering.

`sw/mlkem_driver.py` supplies the same API for a Python simulation transport and a PYNQ transport using a dedicated direct-register, 32-bit address AXI DMA. PYNQ recovery stops a failed transaction and resets DMA before releasing its buffers. Tests exercise MMIO/DMA sequencing, timeout and format-error recovery using a fake device. Board verification remains pending. [AMD AXI DMA direct register map](https://docs.amd.com/r/en-US/pg021_axi_dma/Direct-Register-Mode-Register-Address-Map)

```powershell
python -m unittest verification.test_driver -v
python verification/run_rtl.py --axi-only --keygen-acvp "$env:TEMP/ML-KEM-keyGen-FIPS203.json"
vivado -mode batch -source fpga/build_pynq_z2.tcl
```

The Vivado script targets the PYNQ-Z2 board preset, 100 MHz PS fabric clock and an xc7z020clg400-1. A successful build exports `mlkem.bit`, `mlkem.hwh`, utilization and timing reports under `build/pynq-z2/artifacts`. The Verilog block-design boundary passed Icarus and the Tcl file passed a syntax-completeness check. Vivado IP validation, synthesis, routing and hardware execution are pending. Copy the repo and matching bitstream/handoff files to the board before running the release test there.

```bash
python -m sw.board_smoke build/pynq-z2/artifacts/mlkem.bit --jobs 1000 --csv board-latency.csv
```

## S9 checkpoint: banked NTT prototype

`ntt_banked` supports one, two and four lanes with two sets of eight banks. The row is the high five address bits. The bank is the XOR of three 3-bit slices of the coefficient index, with zero extension of the highest slice. Each stage changes one logical address bit and therefore alternates one bank bit. Indexing a row of each canonical bank issues four disjoint butterfly pairs per clock in the four-lane configuration. The two-cycle pipeline retires write addresses alongside results. The final inverse stage folds in normalization.

```powershell
python -m verification.banked_ntt
python verification/run_rtl.py --banked-only --seed 204
```

The Python checker verifies full coefficient coverage, one read and one write per applicable bank per cycle, and exact results for both transform directions. Icarus measured **910, 462 and 238 cycles** for the one-, two- and four-lane variants respectively, with coefficients already resident.

### Selectable KEM integration

`poly_engine` selects the banked transform at elaboration with `NTT_LANES=1,2,4`. Zero retains the scalar board baseline. The integrated interface moves one coefficient per clock between the existing scalar working bank and the banked NTT, overlapping each synchronous read with the previous coefficient's write. Both transfers and their handshakes add 516 clocks. The integrated one-, two- and four-lane transforms take 1,426, 978 and 754 simulated clocks. The scalar engine continues to perform the quadratic base multiply, add and subtract. Both engine memories and read latches are cleared by the controller scrub.

| ML-KEM-768 operation | Scalar cycles | Four-lane cycles | Cycle reduction |
|---|---:|---:|---:|
| KeyGen | 57,420 | 51,193 | 10.8% |
| Encapsulation | 59,799 | 51,505 | 13.9% |
| Decapsulation | 77,438 | 64,739 | 16.4% |

These figures use the same NIST-derived byte streams, deterministic backpressure and cleanup in both simulations. Valid and modified ciphertexts with the same key had matching monitored control traces, including 64,739 clocks for both ML-KEM-768 decapsulation cases in the four-lane build. AXI simulation also exercised all three operations with four lanes. Both configurations matched all 180 NIST operation fixtures and 15 local timing and error cases in compiled Verilator runs after the area changes. The standalone RTL stream regression also passed 25 hash, nine sampler, one rejection, 12 codec and 81 key-check cases. Verilator lint elaborated both configurations with nonfatal RTL warnings.

```powershell
python verification/run_rtl.py --kem-only --ntt-lanes 4 --keygen-acvp "$env:TEMP/ML-KEM-keyGen-FIPS203.json" --acvp "$env:TEMP/ML-KEM-encapDecap-FIPS203.json"
python verification/run_rtl.py --axi-only --ntt-lanes 4 --keygen-acvp "$env:TEMP/ML-KEM-keyGen-FIPS203.json"
vivado -mode batch -source fpga/build_pynq_z2.tcl -tclargs build/pynq-z2-four-lane 4
```

The Vivado script records the synthesized area before routing and the requested and PS-configured fabric frequency. On Linux, `sh fpga/estimate_xc7.sh` can compare generic Series-7 resource mappings for the two configurations with sv2v and Yosys. Select a default after measuring both routed frequency and host-observed latency. Hash/matrix-generation overlap remains a separate optimization.

### Coefficient RAM area

The scalar transform and base multiply always address pairs that differ by exactly one bit. The scalar store uses XOR of the address bits as the bank and the upper seven bits as the row, so each pair lands in different single-port memories. Host and elementwise accesses still use one port. The scalar regression asserts this bank invariant and the KEM regression checks both parity halves after scrub.

On the same sv2v 0.0.13 and Yosys 0.9 Series-7 mapping flow, the standalone scalar polynomial engine fell from 21,347 estimated logic cells with the old dual-port structure to 4,641 with parity banking. The updated four-lane polynomial engine maps to 14,237 estimated logic cells, including the scalar datapath and transfer RAM. These are synthesis estimates for the polynomial submodule. Timing and whole-board utilization require the Vivado routed design.

The sponge now uses per-byte absorb enables and applies both Keccak padding masks to the addressed bytes. The compression codec uses a 24-bit fixed reciprocal and one correction against the next multiple of 3329. This preserves the exact integer quotient for every representable numerator. The same synthesis flow estimated 8,661 logic cells for one complete sponge, down from 13,845, and 566 for quantization, down from 3,631.

The updated complete accelerator wrapper mapped to 47,967 estimated logic cells with the scalar polynomial engine and 72,537 with four NTT lanes. This Series-7 preflight excludes the DMA, PS interfaces and block-design interconnect. The XC7Z020 has 53,200 LUTs, so try the scalar build first and consolidate shared engines before targeting this board with four lanes. Vivado utilization and timing remain the release checks. [AMD Zynq-7000 device resources](https://docs.amd.com/api/khub/documents/juMnxca71Tf2gfjmNyjM8A/content)
