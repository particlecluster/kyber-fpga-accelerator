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
- sw/  : Python / PYNQ host application drivers & Jupyter notebooks
- docs/: Architecture diagrams, specifications, & research notes
