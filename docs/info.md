<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A pipelined [bfloat16](https://en.wikipedia.org/wiki/Bfloat16_floating-point_format) floating-point unit that adds,
subtracts and multiplies, written in TL-Verilog to show how clock gating affects a design. Its add and multiply paths
are separate four-stage pipelines that share a rounding stage. In TL-Verilog, each stage's logic is under a "when"
condition (an operation is in that stage of that path), and the TL-Verilog compiler, SandPiper, turns those
conditions into gated clocks, so idle stages are not clocked. Sibling projects build the same design with clock
enables and with no gating, for comparison.

Results are rounded to nearest, ties to even. Subnormal operands are treated as zero, results below the normal range
are flushed to zero, and NaN results are 0x7FC0. There are no exception flags.

## How to test

Load operands A and B a byte at a time, then start an operation:

| Pins | Function |
| --- | --- |
| `ui[7:0]` | Data byte to write |
| `uio[1:0]` | Byte to write: 0: A[7:0], 1: A[15:8], 2: B[7:0], 3: B[15:8] |
| `uio[2]` | Write the data byte (on each clock while high; usable from the next cycle) |
| `uio[3]` | Negate B (so A − B, or −(A × B)) |
| `uio[4]` | Multiply (vs. add) |
| `uio[5]` | Go: start an operation (one on each clock while high) |
| `uio[6]` | Output the result's high byte (vs. its low byte) |
| `uo[7:0]` | The selected byte of the latest result |

A result appears on `uo` five clocks after its operation starts, and stays until the next result. For example, for
1.5 + 2.25: write 0xC0, 0x3F, 0x10, 0x40 to bytes 0-3, then set go for one clock; five clocks later, `uo` reads 0x70
(and 0x40 with `uio[6]` high), so 0x4070 = 3.75.

## External hardware

None. (A microcontroller, such as the demo board's, can drive the inputs.)
