# CRYSTALS-Kyber FPGA Accelerator (kyber-fpga-accelerator)

Hardware-accelerated CRYSTALS-Kyber (NIST FIPS 203 / ML-KEM) coprocessor on Xilinx Zynq-7000 / UltraScale+ SoC featuring a pipelined Number Theoretic Transform (NTT) core and Python-based control via PYNQ.

## Overview
- **Algorithm:** CRYSTALS-Kyber (ML-KEM, q = 3329, n = 256)
- **Target Platform:** Xilinx Zynq SoC (PL: FPGA fabric, PS: ARM Cortex core running Linux/PYNQ)
- **Acceleration Focus:** High-speed NTT / INTT / Pointwise Polynomial Multiplier
- **Interface:** AXI4-Lite (Control & Status), AXI4-Stream / AXI-DMA (Data transfers)

## Repository Structure
- rtl/ : Verilog / SystemVerilog HDL source files
- tb/  : Testbenches & simulation verification
- sw/  : Python host API, PYNQ DMA transport and board interoperability test
- fpga/ : PYNQ-Z2 build and Series-7 resource estimation scripts
- verification/ : Python ML-KEM reference and RTL regression runner
- docs/: Architecture diagrams, specifications, & research notes

## Run the accelerator in simulation

The RTL implements ML-KEM-512, ML-KEM-768 and ML-KEM-1024 KeyGen, encapsulation and decapsulation. From the repository root with Python 3.10+ and Icarus Verilog on PATH:

```text
python verification/run_rtl.py
python verification/run_rtl.py --kem-only --ntt-lanes 4
python -m unittest verification.test_driver
```

The default KEM uses the scalar polynomial engine. The optional 1-, 2- and 4-lane configurations accelerate NTT and inverse NTT. The [build plan](docs/mlkem_build_plan.md) records external vector provenance, cycle comparisons and the PYNQ-Z2 release checks. Routed timing and hardware interoperability remain pending.
