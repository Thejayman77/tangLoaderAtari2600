# Upstream machine files

The Atari 2600 machine (6507 CPU via T65, 6532 RIOT, TIA, cartridge bank
switching, cartridge-type detector) from **A2600Nano** by MiSTle-Dev,
https://github.com/MiSTle-Dev/A2600Nano, commit `fbc50ec46b75e86e79df7e8846025a616446abd5`
(Thu May 7 22:16:40 2026 +0200). GPL-3.0 (LICENSE, from that repository). A2600Nano ports the
MiSTer Atari 2600 core; the machine goes back to Retromaster's A2601
(copyright notices in the files).

Imported files (subsequent modifications listed below; only these files; the A2600Nano board tops, video, OSD,
SD and controller code are not used):

- A2601Core.vhd
- A2601top.vhd
- A6507.vhd
- A6532.vhd
- TIA/Common.vhd
- TIA/NTSCLookups.vhd
- TIA/TIA.vhd
- TIA/VGAColorTable.vhd
- TIA/audio_argh2600.vhd
- detect2600.sv
- t65/T65.vhd
- t65/T65_ALU.vhd
- t65/T65_MCode.vhd
- t65/T65_Pack.vhd

Changes made for tangLoader live in this repository's own files or are
listed here, file by file, when an upstream file has to be edited:

- A2601top.vhd: new output O_COLU (the TIA's 7-bit colour index, which
  A2601 already produced but A2601top left open). The tangLoader frame
  buffer stores the index and converts it to RGB on the display side.
- A6507.vhd: the CPU's clock enable is `clk_en and (rdy or cpuWe)`, the
  form upstream left commented out on that line, instead of plain `clk_en`.
  With plain `clk_en` the CPU is meant to stall through T65's own Rdy input;
  in this build on the Tang Nano 20K it never did. A bus trace on hardware
  (2026-11-27) showed RDY low from the TIA (WSYNC pending) while the CPU
  kept fetching and executing. Every WSYNC was ignored, so frames came out
  at 101-170 lines and the screen stayed black. Gating the enable stalls
  only on read cycles, like the real 6502 and like T65's Rdy logic. Why
  T65's Rdy path did not work in this build is not known.
- A6532.vhd and A2601Core.vhd: the RIOT's ports `pa` and `pb` are inputs
  (`in`, were `inout`), and A6532's `pa(i) <= 'Z'` / `pb(i) <= 'Z'` are
  commented out. Upstream already commented out the RIOT's real drivers
  (its "TEMPORARY FIX"), so the ports were inputs in practice; the leftover
  'Z' drivers stopped GHDL synthesis (two drivers per bit). No change in
  the Gowin build (same timing figures, 2026-11-27).
- Save states (docs/STATES.md, 2026-11-27): every machine register is on a
  shift chain. Each entity with registers gets `ss_en`, `ss_i`, `ss_o`
  (inputs default to '0'); while `ss_en` is high, every register shifts one
  place per clock instead of its normal update, segment by segment in a fixed
  order (A2601top's own registers, the cartridge RAM's output register, the
  paddles, then in A2601 the CPU, the RIOT and the TIA). The shift code was
  generated with tools/ss_seg.py. File by file:
  - T65.vhd: shift branches in its five clocked processes. Their
    asynchronous resets are held off while `ss_en` (`... and ss_en = '0'`),
    since Res_n and Res_n_i are on the chain. ALU_Op_r, Write_Data_r and
    Set_Addr_To_r (enumerations) are held as bit vectors (`*_q`) and
    decoded, so any bit pattern can shift through them.
  - TIA.vhd: shift branches in lfsr6, cntr2, cntr3, player, missile, ball,
    paddle and TIA. Processes that had their enable in the clock condition
    (`clk'event and clk = '1' and count = '1'`) are written as the clock
    edge, then the enable. The registers of TIA's bus/register process are
    split off into their own clocked process (same registers, same inputs).
  - audio_argh2600.vhd: shift branch (its clock enable moved inside the
    edge). lfsr4, lfsr5, lfsr9, cnt3 and toggled are given power-up values
    (zero, as the FPGA starts them), so simulation runs them instead of
    holding them unknown.
  - A6532.vhd: ramx8 gets a second port (b_*, its own clock) for the
    save-state session, and its output register goes on the chain without
    losing block RAM: after a burst the output comes from the chain's copy
    until port A's next read. Its machine-side accesses are held off while
    `ss_en`. The memory array itself moves out into ramx8_mem
    (src/ramx8_mem.v for the FPGA build, sim/ramx8_mem.vhd for GHDL),
    because Gowin's VHDL synthesis does not infer a RAM written from two
    clocked processes. The RIOT's register writes are split off into their own clocked
    process (same condition).
  - A6507.vhd, A2601Core.vhd: the chain (and the RIOT RAM's second port)
    passed through.
  - A2601top.vhd: the chain and the session's port to both RAMs (`ssm_*`).
    DpcClockDivider is given a power-up value (zero), as above.
- DPC music modes (A2601top.vhd, two places): indexed `n - 5` for data
  fetcher n, not `5 - n` (out of range for fetchers 6 and 7), and a read
  steps fetchers 5-7 only with music off, as Stella (docs/STATES.md
  section 9).
- No port in the machine has a default value (T65.vhd, TIA.vhd and the
  save-state ports everywhere), and A6507.vhd connects T65's BCD_en
  ('1', the default it had): Gowin's VHDL synthesis bound defaulted ports
  wrongly (docs/STATES.md 11.1b).

2026-12-06: added dated JSJ modification notices to the seven modified
machine files listed above; original notices and executable HDL retained.
