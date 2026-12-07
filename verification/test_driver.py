"""Host ABI tests using the Python reference and a fake MMIO/DMA device."""

import unittest

from sw import mlkem_driver as driver
from sw.board_smoke import verify_jobs


class Buffer(bytearray):
    def __init__(self, length, address):
        super().__init__(length)
        self.physical_address = address
        self.closed = False

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.closed = True

    def flush(self):
        pass

    def invalidate(self):
        pass

    def fill(self, value):
        self[:] = bytes([value]) * len(self)


class Registers(dict):
    def __init__(self, on_write, **values):
        super().__init__((int(address), value) for address, value in values.items())
        self.on_write = on_write

    def read(self, address):
        return self.get(address, 0)

    def write(self, address, value):
        self[address] = value
        self.on_write(address, value)


class Device:
    def __init__(self):
        self.reference = driver.SimulationTransport()
        self.core = Registers(self.core_write)
        self.core[driver.VERSION] = 0x00010000
        self.dma = Registers(self.dma_write)
        self.buffers = {}
        self.timeout_next = False
        self.reset_count = 0

    def allocate(self, shape, dtype):
        assert dtype == "uint8"
        address = 4096 * (len(self.buffers) + 1)
        buffer = Buffer(shape[0], address)
        self.buffers[address] = buffer
        return buffer

    def core_write(self, address, value):
        if address == driver.COMMAND:
            self.core[driver.STATUS] = driver.BUSY if value == 1 else 0

    def dma_write(self, address, value):
        if address == driver.DMA_TX_CONTROL and value == driver.DMA_RESET:
            self.reset_count += 1
            self.dma[address] = 0
            self.dma[driver.DMA_TX_STATUS] = self.dma[driver.DMA_RX_STATUS] = 0
        if address != driver.DMA_TX_LENGTH or self.timeout_next:
            return
        config = self.core[driver.CONFIG]
        tx = self.buffers[self.dma[driver.DMA_TX_ADDR]]
        rx = self.buffers[self.dma[driver.DMA_RX_ADDR]]
        assert rx and self.dma[driver.DMA_RX_LENGTH] == len(rx)
        try:
            rx[:] = self.reference.exchange(config & 3, (config >> 2) & 3, bytes(tx), len(rx))
        except ValueError:
            self.core[driver.STATUS] = driver.DONE | driver.FORMAT_ERROR
        else:
            self.dma[driver.DMA_TX_STATUS] = self.dma[driver.DMA_RX_STATUS] = driver.DMA_IDLE
            self.core[driver.STATUS] = driver.DONE
            self.core[driver.CYCLE_LOW] = 1234


class DriverTest(unittest.TestCase):
    def test_round_trip_all_levels(self):
        device = Device()
        transport = driver.PynqTransport(device.core, device.dma, allocate=device.allocate)
        client = driver.MLKEM(transport)
        for level in driver.LEVELS:
            ek, dk = client.keygen_deterministic(level, bytes(range(32)), bytes(32))
            ciphertext, expected = client.encaps_deterministic(level, ek, bytes([255]) * 32)
            self.assertEqual(client.decaps(dk, ciphertext, level), expected)
            mutated = bytes([ciphertext[0] ^ 1]) + ciphertext[1:]
            self.assertNotEqual(client.decaps(dk, mutated, level), expected)
        self.assertEqual(transport.last_cycles, 1234)
        self.assertTrue(all(buf.closed and not any(buf) for buf in device.buffers.values()))

    def test_timeout_and_format_recovery(self):
        device = Device()
        transport = driver.PynqTransport(device.core, device.dma, timeout=0.01, allocate=device.allocate)
        client = driver.MLKEM(transport)
        device.timeout_next = True
        with self.assertRaises(TimeoutError):
            client.keygen()
        device.timeout_next = False
        with self.assertRaises(ValueError):
            client.encaps(bytes([255]) * 1184)
        self.assertEqual(device.reset_count, 2)
        ek, dk = client.keygen()
        self.assertEqual((len(ek), len(dk)), (1184, 2400))
        self.assertTrue(all(buf.closed and not any(buf) for buf in device.buffers.values()))

    def test_board_smoke_runner(self):
        device = Device()
        transport = driver.PynqTransport(device.core, device.dma, allocate=device.allocate)
        verify_jobs(driver.MLKEM(transport), 3, None)


if __name__ == "__main__":
    unittest.main()
