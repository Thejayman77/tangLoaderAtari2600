# Memory and logic budget (synthesized)

Measured 2026-11-26 with Gowin's synthesis and place-and-route (GW2AR-18C,
the Nano 20K) on a skeleton of the whole core: experiments/budget. Rerun:

    FB_BUFS=1 ROM_KB=32 zsh experiments/budget/run.sh   # 0, 1 or 2 frame buffers; ROM size in KB

The skeleton is not the core. It is wired end to end so synthesis keeps
everything a real core has:

- the platform fabric from ../tangLoader (shell on the 57.6 MHz pixel
  clock, USB port + poller, hotkeys, in-game menu window, volume + I2S out,
  core options, DVI out);
- the upstream machine (A2601top: T65 CPU, RIOT with its 128-byte RAM,
  TIA, all bank-switching logic, Superchip RAM) on the gated colour clock,
  and the upstream cartridge-type detector (detect2600);
- the cartridge ROM, written by the shell stream, read by the machine;
- a frame buffer written by the TIA (7-bit colour index per pixel) and read
  by the 1024 x 600 output, a 128-entry palette, the menu overlay and the
  TIA's sound to the I2S block.

The chip has **46 BSRAM blocks** of 18 Kbit, 20,736 LUTs and 15,750
registers.

## Results

| build | BSRAM | logic (LUT+ALU) | registers | result |
|---|---|---|---|---|
| 1 frame buffer, 32 KB ROM | **46/46** | 8134 (40%) | 2951 (19%) | fits, nothing left; timing met (pclk 58.05 MHz for 57.6) |
| 2 frame buffers, 32 KB ROM | - | - | 118,955 needed | does not fit: the second buffer spills into flip-flops |
| 1 frame buffer, 64 KB ROM | - | - | 151,724 needed | does not fit: the extra ROM spills into flip-flops |
| no frame buffer (2-row line buffer; frames in SDRAM), 64 KB ROM | **43/46** | 7899 (39%) | 2930 (19%) | fits, 3 blocks spare |

Where the 46 blocks go in the first build (synthesis resource report,
budget_syn_rsc.xml):

| user | blocks |
|---|---|
| shell (512-byte buffer) | 1 |
| USB block | 2 |
| in-game menu window (cells + font) | 4 |
| machine: RIOT RAM (128 B), Superchip RAM (2 KB) | 2 |
| palette, 128 x 24 bit (could move to LUTs) | 2 |
| cartridge ROM, 32 KB | 16 |
| frame buffer, 160 x 240 x 7 bit (2048 x 9 per block) | 19 |
| **total** | **46** |

Fixed by the platform and the machine: 9 blocks. Everything else is ROM and
picture.

## What this means

- **One frame buffer and a 32 KB ROM in BSRAM is the whole chip.** With the
  locked display mode (docs/VIDEO.md) a single buffer could show 262-line
  games at exact speed, but only by racing the beam: games with other frame
  lengths would tear, ROMs stop at 32 KB, and no block is left for anything
  later (save-state previews, cartridge RAM for EF/3E, a bigger palette).
  Moving the palette into LUTs would free 2 blocks.
- **Two frame buffers do not fit with any ROM worth having** (2 x 19 + 9 =
  47 already), so tear-free buffering (VIDEO.md's three buffers) needs the
  frames in SDRAM.
- **Frames in SDRAM** leave BSRAM for a ROM of up to 64 KB, covering the
  64 KB F0 and 32-in-1 carts that upstream implements.
- ROMs above 64 KB (the 3E / 3F homebrews, which upstream does not
  implement past 8 KB anyway) would need the ROM in SDRAM too. Not planned.
- Logic is not the constraint: 39-40% here, against the NES core's 61%.

## 43/46 is the skeleton's number, not the finished core's

The SDRAM build above has the line buffer but no SDRAM controller, no write
FIFO and none of the core's own extras. Estimate for the finished core,
until it is built:

| addition | BSRAM | logic |
|---|---|---|
| skeleton, frames in SDRAM, 64 KB ROM (measured) | 43 | 7899 LUT+ALU, 2930 regs |
| SDRAM controller (NES core's as reference) | 0 | about 1150 LUT, 125 regs |
| write FIFO (machine -> controller, a few entries) | 0 (LUT RAM) | small |
| buffer roles, row counts, VBLANK span tracking, alignment | 0 | small |
| sound box filter and handshake | 0 | small |
| **estimate** | **43-44 of 46** | **about 45% of LUTs** |

The margin is 2-3 blocks; the palette's 2 (movable to LUTs) are the
reserve. Each build's synthesis report replaces this estimate.

Measured, first full core (2026-11-26): **44/46 BSRAM**, 10180 logic
(50%), 3977 registers. Smooth scaling needs several reads a clock: the
palette moved into LUTs (four read ports, no block RAM), the line buffer
has a second copy and a small LUT-RAM side buffer, so the block count did
not change. Timing met: pclk 77.1 MHz (57.6 needed), mclk 17.8 MHz (3.6
needed).

## Decision

Frames in SDRAM with a 64 KB ROM in BSRAM, together with the locked
1538 x 625 display mode (docs/VIDEO.md). It needs a new platform block,
fabric/sdram.
