# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0

# Tests the bfloat16 FPU (see docs/info.md) through its pins, against a reference model. Set FPU_TEST_OPS for more
# (or fewer) random operations.

import math
import os
import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer

WR, NEG, MUL, GO, HI = 1 << 2, 1 << 3, 1 << 4, 1 << 5, 1 << 6


def to_float(x):
    """A bfloat16 as a float, with subnormals as zero."""
    if (x >> 7) & 0xFF == 0:
        return -0.0 if x & 0x8000 else 0.0
    return struct.unpack(">f", struct.pack(">I", x << 16))[0]


def to_bf16(r):
    """A float as a bfloat16, rounded to nearest, ties to even, with values below the normal range flushed to
    zero."""
    if math.isnan(r):
        return 0x7FC0
    d = struct.unpack(">Q", struct.pack(">d", r))[0]
    sign = (d >> 63) << 15
    exp = ((d >> 52) & 0x7FF) - 896  # (Before rounding.)
    if exp <= 0:
        return sign
    man = d & ((1 << 52) - 1)
    sig = (1 << 7 | man >> 45) + ((man >> 44) & 1 and ((man >> 45) & 1 or man & ((1 << 44) - 1) != 0))
    exp += sig >> 8
    return sign | 0x7F80 if exp >= 255 else sign | exp << 7 | sig & 0x7F


def expected(a, b, ctrl):
    b ^= 0x8000 if ctrl & NEG else 0
    return to_bf16(to_float(a) * to_float(b) if ctrl & MUL else to_float(a) + to_float(b))


def operands(rng):
    """Random operands, biased toward interesting cases."""
    specials = [0x0000, 0x8000, 0x7F80, 0xFF80, 0x7FC0, 0x0001, 0x0080, 0x7F7F, 0x3F80, 0xBF80]
    a = rng.choice(specials) if rng.random() < 0.1 else rng.getrandbits(16)
    kind = rng.random()
    if kind < 0.1:
        b = rng.choice(specials)
    elif kind < 0.4:  # Nearby, for cancellation and rounding.
        b = (a & 0x7FFF) + rng.randint(-0x100, 0x100) & 0x7FFF | rng.getrandbits(1) << 15
    elif kind < 0.7:  # Exponents near 127, for products in range.
        b = rng.getrandbits(1) << 15 | rng.randint(110, 145) << 7 | rng.getrandbits(7)
        a = a & 0x807F | rng.randint(110, 145) << 7
    else:
        b = rng.getrandbits(16)
    return a, b


async def step(dut, ui=0, uio=0):
    """Apply inputs across one rising clock edge."""
    dut.ui_in.value = ui
    dut.uio_in.value = uio
    await FallingEdge(dut.clk)


async def write(dut, a, b):
    for addr, byte in enumerate([a & 0xFF, a >> 8, b & 0xFF, b >> 8]):
        await step(dut, byte, WR | addr)


async def read(dut):
    """The latest result."""
    dut.uio_in.value = 0
    await Timer(1, unit="ns")
    lo = int(dut.uo_out.value)
    dut.uio_in.value = HI
    await Timer(1, unit="ns")
    return int(dut.uo_out.value) << 8 | lo


def check(a, b, ctrl, res):
    exp = expected(a, b, ctrl)
    op = ("*" if ctrl & MUL else "+") + ("-" if ctrl & NEG else "")
    assert res == exp, f"{a:04x} {op} {b:04x} = {res:04x}, expected {exp:04x}"


@cocotb.test()
async def test_project(dut):
    dut._log.info("Start")
    clock = Clock(dut.clk, 10, unit="us")
    cocotb.start_soon(clock.start())

    dut._log.info("Reset")
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)
    assert dut.uio_oe.value == 0

    rng = random.Random(1)
    ctrls = [0, NEG, MUL, MUL | NEG]

    n = int(os.environ.get("FPU_TEST_OPS", 2000))
    dut._log.info(f"{n} operations, one at a time")
    for _ in range(n):
        a, b = operands(rng)
        ctrl = rng.choice(ctrls)
        await write(dut, a, b)
        await step(dut, 0, GO | ctrl)
        for _ in range(4):
            await step(dut)
        check(a, b, ctrl, await read(dut))

    dut._log.info("Back-to-back operations")
    for _ in range(50):
        a, b = operands(rng)
        await write(dut, a, b)
        res = [0] * len(ctrls)
        for sel in [0, HI]:  # Read the low bytes, then repeat for the high.
            for ctrl in ctrls:
                await step(dut, 0, GO | ctrl | sel)
            for i in range(len(ctrls)):
                await step(dut, 0, sel)
                res[i] |= int(dut.uo_out.value) << (8 if sel else 0)
        for ctrl, r in zip(ctrls, res):
            check(a, b, ctrl, r)
