"""Host API for the ML-KEM byte-stream ABI, with simulation and PYNQ transports."""

from contextlib import ExitStack
from secrets import token_bytes
from threading import Lock
from time import monotonic, sleep

KEYGEN, ENCAP, DECAP = range(3)
LEVELS = {512: (0, 800, 1632, 768), 768: (1, 1184, 2400, 1088), 1024: (2, 1568, 3168, 1568)}

VERSION, CONFIG, COMMAND, STATUS = 0x00, 0x04, 0x08, 0x0C
IRQ_STATUS, CYCLE_LOW, CYCLE_HIGH = 0x10, 0x18, 0x1C
BUSY, DONE, FORMAT_ERROR = 1, 2, 4
DMA_TX_CONTROL, DMA_TX_STATUS, DMA_TX_ADDR, DMA_TX_LENGTH = 0x00, 0x04, 0x18, 0x28
DMA_RX_CONTROL, DMA_RX_STATUS, DMA_RX_ADDR, DMA_RX_LENGTH = 0x30, 0x34, 0x48, 0x58
DMA_HALTED, DMA_IDLE, DMA_ERROR = 1, 2, 0x70
DMA_RUN, DMA_RESET = 1, 4


def parameters(level):
    try:
        return LEVELS[level]
    except KeyError:
        raise ValueError("ML-KEM level must be 512, 768, or 1024") from None


class MLKEM:
    def __init__(self, transport):
        self.transport = transport

    def keygen(self, level=768):
        return self.keygen_deterministic(level, token_bytes(32), token_bytes(32))

    def encaps(self, ek, level=768):
        return self.encaps_deterministic(level, ek, token_bytes(32))

    def decaps(self, dk, ciphertext, level=768):
        index, _, dk_size, ct_size = parameters(level)
        if len(dk) != dk_size or len(ciphertext) != ct_size:
            raise ValueError("invalid decapsulation key or ciphertext length")
        return self.transport.exchange(DECAP, index, bytes(dk) + bytes(ciphertext), 32)

    def keygen_deterministic(self, level, d, z):
        index, ek_size, dk_size, _ = parameters(level)
        if len(d) != 32 or len(z) != 32:
            raise ValueError("keygen expects independent 32-byte d and z values")
        result = self.transport.exchange(KEYGEN, index, bytes(d) + bytes(z), ek_size + dk_size)
        return result[:ek_size], result[ek_size:]

    def encaps_deterministic(self, level, ek, message):
        index, ek_size, _, ct_size = parameters(level)
        if len(ek) != ek_size or len(message) != 32:
            raise ValueError("invalid encapsulation key or message length")
        result = self.transport.exchange(ENCAP, index, bytes(ek) + bytes(message), ct_size + 32)
        return result[:ct_size], result[ct_size:]


class SimulationTransport:
    """Use the Python reference to exercise the host ABI without an FPGA."""

    def exchange(self, operation, level, frame, output_size):
        from verification import mlkem

        rank = level + 2
        if operation == KEYGEN:
            ek, dk = mlkem.keygen(rank, frame[:32], frame[32:])
            result = ek + dk
        elif operation == ENCAP:
            secret, ciphertext = mlkem.encaps(rank, frame[:-32], frame[-32:])
            result = ciphertext + secret
        elif operation == DECAP:
            dk_size = 768 * rank + 96
            result = mlkem.decaps(rank, frame[:dk_size], frame[dk_size:])
        else:
            raise ValueError("invalid ML-KEM operation")
        if len(result) != output_size:
            raise RuntimeError("unexpected ML-KEM response size")
        return result


def wait_until(predicate, deadline, description):
    while not predicate():
        if monotonic() >= deadline:
            raise TimeoutError(description)
        sleep(0.0002)


class PynqTransport:
    """Use one exclusive, 32-bit address, direct-register AXI DMA instance."""

    def __init__(self, registers, dma_registers, timeout=1.0, allocate=None):
        if not timeout > 0:
            raise ValueError("timeout must be positive")
        if allocate is None:
            from pynq import allocate
        if registers.read(VERSION) != 0x00010000:
            raise RuntimeError("unsupported ML-KEM FPGA ABI")
        self.registers = registers
        self.dma = dma_registers
        self.timeout = timeout
        self.allocate = allocate
        self.last_cycles = None
        self.lock = Lock()
        self.quarantined_buffers = None

    def exchange(self, operation, level, frame, output_size):
        with self.lock:
            if self.quarantined_buffers is not None:
                raise RuntimeError("DMA recovery failed. Reset the overlay before issuing another job.")
            deadline = monotonic() + self.timeout
            wait_until(lambda: not self.registers.read(STATUS) & BUSY, deadline, "ML-KEM core busy")
            with ExitStack() as buffers:
                tx = buffers.enter_context(self.allocate(shape=(len(frame),), dtype="uint8"))
                rx = buffers.enter_context(self.allocate(shape=(output_size,), dtype="uint8"))
                if any(not 0 <= buf.physical_address <= 0xFFFFFFFF for buf in (tx, rx)):
                    raise ValueError("the overlay requires 32-bit DMA physical addresses")
                tx[:] = memoryview(frame)
                tx.flush()
                rx.invalidate()
                try:
                    self._start(operation, level, tx, rx, len(frame), output_size, deadline)
                    wait_until(self._completed, deadline, "ML-KEM DMA transaction timed out")
                    if self.dma.read(DMA_RX_LENGTH) != output_size:
                        raise RuntimeError("DMA response length does not match the ABI")
                    rx.invalidate()
                    low = self.registers.read(CYCLE_LOW)
                    self.last_cycles = low | (self.registers.read(CYCLE_HIGH) << 32)
                    return bytes(rx)
                except BaseException as failure:
                    try:
                        self._recover()
                    except Exception as recovery_error:
                        self.quarantined_buffers = buffers.pop_all()
                        raise RuntimeError(f"DMA recovery failed and buffers were retained: {recovery_error}") from failure
                    raise
                finally:
                    if self.quarantined_buffers is None:
                        for buffer in (tx, rx):
                            buffer.fill(0)
                            buffer.flush()

    def _start(self, operation, level, tx, rx, input_size, output_size, deadline):
        self.dma.write(DMA_TX_CONTROL, DMA_RUN)
        self.dma.write(DMA_RX_CONTROL, DMA_RUN)
        wait_until(
            lambda: not (self.dma.read(DMA_TX_STATUS) | self.dma.read(DMA_RX_STATUS)) & DMA_HALTED,
            deadline,
            "AXI DMA channels did not start",
        )
        self.registers.write(IRQ_STATUS, 1)
        self.registers.write(CONFIG, operation | (level << 2) | (input_size << 16))
        self.dma.write(DMA_RX_ADDR, rx.physical_address)
        self.dma.write(DMA_RX_LENGTH, output_size)
        self.registers.write(COMMAND, 1)
        self.dma.write(DMA_TX_ADDR, tx.physical_address)
        self.dma.write(DMA_TX_LENGTH, input_size)

    def _completed(self):
        status = self.registers.read(STATUS)
        if status & DONE and status & FORMAT_ERROR:
            raise ValueError("accelerator rejected the ML-KEM input frame")
        tx = self.dma.read(DMA_TX_STATUS)
        rx = self.dma.read(DMA_RX_STATUS)
        if (tx | rx) & DMA_ERROR:
            raise RuntimeError("AXI DMA reported a transfer error")
        return bool(status & DONE and tx & DMA_IDLE and rx & DMA_IDLE)

    def _recover(self):
        deadline = monotonic() + self.timeout
        self.registers.write(COMMAND, 2)
        self.dma.write(DMA_TX_CONTROL, DMA_RESET)
        wait_until(lambda: not self.dma.read(DMA_TX_CONTROL) & DMA_RESET, deadline, "AXI DMA reset timed out")
        wait_until(lambda: not self.registers.read(STATUS) & BUSY, deadline, "ML-KEM abort timed out")
