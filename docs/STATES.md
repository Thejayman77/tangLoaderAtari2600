# Save states: state inventory and the freeze/access contract

The save-state plan (2026-11-27): simulation (done, sim/machine) -> this
inventory and contract (step 2, done) -> the Atari save/restore proof in
GHDL (step 3, done: the chain is built into the upstream machine, the proof
is sim/states, section 7) -> the generic S3 format with NES compatibility ->
previews and presentation. Step 4 parts 1 and 2 (the core's engine and the
S3's format 3) are built and tested on the board (section 11.4).

Goal: a save captures the whole machine exactly; a load puts it back
exactly; taking a save changes nothing about what the machine does next.

## 1. Inventory

Counted from GHDL's synthesis of the upstream machine (`ghdl synth`, every
register written in a clocked process, process variables included), so it
is complete for the machine as built, before any optimisation. Gowin's
report (Codex, 2026-11-27) is a little lower (TIA 346, CPU 164, RIOT 46)
because it removes registers nothing reads; a chain keeps those alive, so
the counts below are the ones that matter.

| block | bits | what |
|---|---|---|
| CPU (T65 in A6507) | 177 | A X Y S P PC, IR, cycle counter, address/data latches, ALU buses, interrupt and reset state |
| TIA | 349 | object position counters (lfsr6) and their phase counters, graphics and delay registers, playfield, colors, collisions (15), HMOVE state, VSYNC/VBLANK/WSYNC, input latches, both sound generators (26 each: dividers, poly counters 4/5/9) |
| TIA color table | (24) | RGB output register for O_VIDEO_*: not used by this core, **left out** |
| RIOT | 49 | timer (8), prescaler (11) and interval, interrupt flags and enables, DDRs, port B output register |
| RIOT RAM output register | 8 | |
| cartridge and top level | 415 | DPC (Pitfall II) 346: counters 8x11, tops/bottoms/flags 8x8 each, music modes/flags, clock divider, random; bank registers (bank, banks32, E0 x3, E7 bank/RAM bank, FE latch, last_1FF0), bank-switch address variable (13), clr_a (11), rst/old_rst, paddle enables |
| cartridge RAM output register | 8 | |
| paddles (x4) | 36 | upstream paddle counters (inputs held at "no paddle" today) |
| wrapper, machine clock (a2600_top.v) | 26 | `rom_do` (8, the ROM's output register), `in_m` (18, the inputs as the machine sees them) |
| **chain total** | **1068** | the machine's 1042 (measured in simulation) and the wrapper's 26; plus a 16-bit signature (as the NES chain) |

Memories (not on the chain; read and written through a port):

| memory | size | |
|---|---|---|
| RIOT RAM | 128 B | ramx8, addr width 7 |
| cartridge RAM | 2 KB | ramx8, addr width 11: Superchip 128 B, FA 256 B, CV 1 KB, E7 2 KB (one block, the type picks the window) |

Not machine state (left out on purpose):

- The cartridge ROM (reloaded at launch; the file header identifies it).
- `bs_m`, `sc_m`, `rs_m` (cartridge type, Superchip, ROM size): constant
  for a game; the header records them and a load refuses a mismatch instead
  of restoring them.
- The RIOT's PA7 edge flops: `pa7` is tied to a constant 0 upstream
  (`riot_pa7`), so they never clock.
- Everything on the pixel clock: video capture and frame buffers, the scaler,
  the sound filter, a26_switches, the alignment logic. These are
  presentation, rebuilt deliberately after a load (section 4).

Size: the chain fits the NES design's 256-byte LUT-RAM buffer (2048 bits).
A file: header 1 sector, chain 1, RIOT RAM 1, cartridge RAM 4, preview 75
(160 x 240) = about 82 sectors.

## 2. Freezing

The machine runs on `mclk`, the pixel clock gated by DQCE with `ce`
(a26_clock). Pause holds `ce` low: every machine register stops between two
color-clock edges, wherever the machine is (mid-instruction, mid-line,
inside a WSYNC stall). That point is the save point; nothing is advanced to
reach a "nicer" one.

A state session (the S3 sets it, as the NES's 0xD00) may only open while
paused. While it is open:

- the machine's `ce` belongs to the session: it is low except during a
  chain burst;
- the video writer, the sound path and the alignment logic ignore the
  machine (a burst must not look like color clocks to them);
- the in-game menu stays up.

## 3. Access

**Chain.** Every chained register gets an `ss_en` branch (as the NES's
tl_nes_ss.sv): while `ss_en`, it shifts one place (`ss_i` -> ... -> `ss_o`)
instead of its normal update. A burst raises `ss_en` and gives the machine
exactly N clocks, N = chain length. Save
rotates the chain through the buffer (the machine ends as it was); load
shifts the buffer in. The signature register proves the length matched.
Rules for the burst:

- **Burst clocks keep the machine clock's spacing**, an edge every 16 pixel
  clocks as in normal running (1068 x 16 pixel clocks, about 0.3 ms), not
  one per pixel clock. The timing constraints (src/a2600.sdc) describe mclk
  as pixel clock / 16; at that spacing they cover the shift paths as they
  stand, with no separate scan-mode constraints. `ss_en` comes from a
  pixel-clock register, a path the pixel clock / machine clock relation
  already covers.

- Every register clocked by `mclk` is on the chain, or it is presentation
  that nothing in the machine reads (the color table). There is no third
  kind: a register that neither shifts nor is excluded would take a normal
  step during the burst and change the machine.
- **Asynchronous resets are held off while `ss_en`.** The CPU's flops reset
  asynchronously from `Res_n_i`, which is itself on the chain: shifting
  could pass a 0 through it and clear half the CPU mid-burst. The reset
  becomes `not Res_n_i and not ss_en` (the NES T65 made these resets
  synchronous with `ss_en` first; either works, the gate changes less).
- Memory writes are held off while `ss_en` (the RAMs' write enables gated).
- Inputs: `in_m` is on the chain, so the machine sees the restored input
  values for its first clock after a load, then the live ones.

**Memories.** Both ramx8 blocks become dual-port: port A stays the
machine's (on `mclk`), port B is the session's, on the pixel clock, used
only while the session is open (the machine frozen, so the two ports never
meet). Gowin's dual-port block RAM uses the same blocks (no new BSRAM).
The RAM's output register (the last byte the machine read) is machine
state too, but a block RAM's own output register cannot shift. So the RAM
keeps it, and next to it sit an 8-bit chain register `dsh` and a flag
`ovr`: the first burst clock takes the output into the chain, every burst
clock sets `ovr`, and while `ovr` is set the output comes from `dsh`. Port
A's next read clears it. `ovr` is not on the chain: after any burst it is
1, and the output is right either way.

Enumeration registers (three in T65) are held as bit vectors and decoded:
mid-burst they hold any pattern, which an enumeration cannot.

**Order of a save:** open session -> chain burst (save, rotate) -> read
the chain buffer -> read both RAMs through port B -> read the preview from
the frame buffer -> close. **Load:** check the header (section 5) ->
open -> write both RAMs -> write the chain buffer -> chain burst (load) ->
check the signature -> rebuild presentation -> close. Everything that can
be checked without touching the machine (the header, the file's checksum,
the file read into the S3's memory) is checked before the first RAM write;
a load that fails there leaves the machine untouched and paused. From the
first RAM write on there is no rollback: a load that fails after it (a
transfer error, the signature wrong) leaves the machine paused and marked
invalid. It cannot resume; only a successful load or a reset of the game
clears that, and the menu says so.

## 4. Presentation after a load

- Video: the frame being captured is dropped; capture restarts at the next
  VSYNC; the screen keeps showing the last complete frame (never the
  preview) until then. Queued writes in the SDRAM FIFO are drained before
  the session opens.
- Alignment: rerun the one-time alignment by holding `ce` (the machine does
  not run while held), so the game resumes exactly where it was saved and
  the screen delay is the usual one.
- Sound: the output filter's history is cleared.
- Previews (Load state browsing) show in the frame buffer while the menu
  is open; leaving without loading puts the game's own last frame back.

## 5. File header (Atari part; superseded by the step 4 plan, section 11)

ROM identity (CRC-32 and length), cartridge type and Superchip flag as the
core ran them, the core's state version, chain length, each region's length,
and a checksum over the regions. A load checks all of them before the
session opens.

## 6. Upstream changes (done)

All in upstream/a2600nano, listed file by file in PROVENANCE.md. The shift
code is generated by tools/ss_seg.py, one segment per clocked process.
A2601top's ports: `ss_en`, `ss_i`, `ss_o` (the chain) and `ssm_clk`,
`ssm_we`, `ssm_a`, `ssm_d`, `ssm_q` (both RAMs: 0x000-0x7FF cartridge RAM,
0x800-0x87F RIOT RAM; read data one clock after the address).

## 7. Proof in simulation (sim/states, GHDL)

`zsh sim/states/run.sh [MAXC [SEED]]`, CART=test|f8|e7|dpc|all, MUT=1..6.

- A reference machine runs from reset to MAXC without a stop. The machine
  under test runs the same cartridge with the same inputs per machine
  cycle, on a gated clock as in the core. It is stopped at random points
  and saved (rotating burst, both RAMs read through port B). Now and then
  it runs on and is loaded back to an earlier save, about a third of the
  time after being reset and run elsewhere first, so the load lands on an
  unrelated state. Every machine clock it runs is compared with the
  reference's at the same machine cycle: bus address, color, syncs,
  blanks, both sound outputs. At MAXC both are saved, and the whole chain
  and both RAMs must match.
- A third instance measures the chain length (zeros, then a single 1):
  1042, the count from the segments.
- Cartridges: the tangLoader test cartridge (4 KB), and three synthetic
  ones (sim/states/carts.py, original code): F8 bank switching, E7 with its
  ROM window, 256-byte RAM banks and 1 KB RAM, and DPC (data fetchers,
  flags, random number, music on fetchers 5-7) with F8 banking. No ROM
  downloads.
- Where saves landed is read from the saved chain bits (GHDL 6.0 crashes
  on VHDL external names in this design). Run 2026-11-27, 600,000 machine
  cycles per cartridge (10 frames), seed 1: each cartridge 312 saves and
  18 loads (7 after reset and run), 959,704 machine clocks compared; all
  PASS. Saves landed inside WSYNC stalls, mid-instruction, with the RIOT
  timer expired, during HMOVE (test cartridge), with a tone playing, in
  picture and in VBLANK, and in bank states other than 0 (F8, E7, DPC).
  Seed 2 on the test cartridge: PASS as well.
- DPC music fetchers (DPC cartridge only): from each pair of consecutive
  saves with no load between, once the fetcher is set up (top not 0) and
  with its music mode the same at both ends, the test counts pairs with
  music on (the counter must not have moved) and with music off over 2000+
  color clocks (the cartridge reads every line but for about five at the
  frame change, so it must have moved).
  PASS needs both cases for each of fetchers 5, 6 and 7, with no exception.
  The cartridge switches one fetcher's music off per frame in turn, since
  600,000 machine cycles (color clocks) are only about 10 frames. Seed 1:
  music on 165/179/172 pairs, off 48/38/35; seeds 2 and 3 PASS too.
- The test fails when it should: (1) the CPU's resets not held off: the
  chain breaks (length check). (2) The TIA's color register off the chain,
  (3) the RAMs' writes not held off, (4) one RIOT RAM byte not written back,
  (5) the bank's low bit loaded wrong: each a mismatch at the first
  affected machine clock. (6) DPC fetchers 5-7 stepped with music on
  instead of off (the upstream bug): the fetcher checks fail.
- Not covered: paddles (held at "no paddle"), the machine saved while in
  reset, and the cartridge types the core does not run.
- What this proves is that a save and a load reproduce the modified
  machine exactly. That the modified machine still behaves like the
  original is a separate check: sim/states/baseline.sh runs the machine
  from before the chain (commit c4bbf71) and the current one side by side,
  with the chain held off, on the same cartridges and inputs, comparing
  every machine clock. Run 2026-11-27: all four cartridges identical for
  600,000 machine cycles; with the Color switch flipped on one side it
  fails at the first frame that shows it. Since the DPC fix (section 9)
  the old machine gets the same fix (DPCFIX=all, the default; DPCFIX=idx
  and DPCFIX=0 must fail on the DPC cartridge).
- Both runners check each step on its own (analysis, elaboration, the
  simulator's exit status, then PASS with no FAIL or error in the whole
  log); a simulator that prints PASS and exits non-zero is a failure.

## 8. Cost (Gowin, 2026-11-27)

The chain and the RAM port in the machine, the chain held off by
a2600_top.v, the RAM port live (debug registers 0xB58-0xB5A: address, and
the byte there): logic 10,453 -> 11,929 (51% -> 58%), registers 3,979 ->
4,168, block RAM unchanged (44 of 46). Timing: no setup or hold
violations, pclk 71.5 MHz (57.6 needed), mclk 17.9 MHz (3.6 needed).
Synthesis keeps the machine's hierarchy, so the held-off chain is not
optimised away: this is the cost of the chain itself (paddles and
registers that nothing reads are now kept, since the chain reads them).

Two things the build needs, found on the way:
- The RAM array is a Verilog module for the FPGA build (src/ramx8_mem.v,
  sim/ramx8_mem.vhd its twin for GHDL). Written in VHDL as two clocked
  processes sharing a variable, Gowin's synthesis treated port B as a RAM
  nobody writes and dropped it, tying its pins (the clock among them) to
  an arbitrary data net, which then showed as an extra clock with setup
  and hold violations.
- Port B must be in use, or synthesis does the same with the unused port:
  a2600_top.v drives its address from a register and reads its data
  (0xB58-0xB5A) until the session logic takes it over.

## 9. Found on the way

- Upstream DPC indexed its three music modes with `5 - n` for data fetcher
  n (5-7): out of range for fetchers 6 and 7 (GHDL stops; on hardware the
  index is undefined), so Pitfall II's music may not have been right. Fixed
  (after dd412ee) to `n - 5`, as Stella has it and as the amplitude logic
  already paired mode 0 with fetcher 5, in both places: the data fetcher
  read and the music-mode write. The read also had the step condition
  inverted: Stella steps fetchers 5-7 on a read only with music off (with
  music on its oscillator moves them); upstream stepped them only with
  music on. Now as Stella. Upstream still does not move the counters with
  music on (the amplitude comes from its own clock count), so a game
  reading fetcher 5-7 data in music mode would see them stand still;
  Pitfall II reads only the amplitude. The DPC test cartridge now runs
  music on fetchers 5, 6 and 7, switching each off in turn, and reads their
  data and flags; tb_ss requires every on/off case for each fetcher and
  the counter behavior in it (section 7), and mutation 6 restores the old
  step condition to show the check catches it. The baseline applies the
  same fix to the old machine, so it checks the save-state changes, not
  the DPC fix itself; with only the index fixed it fails on the DPC
  cartridge, and with neither GHDL stops on the index. The reference for
  the fix is Stella's CartDPC.cxx.

## 10. Decided

DPC stays on the chain (2026-11-27): a third of the chain (346 bits)
for one game (Pitfall II), at an estimated few percent of logic, so every
cartridge type can save.

## 11. Step 4 plan (agreed with Codex 2026-11-28)

Three parts, in this order: the core's engine (this repo, proven in GHDL),
the generic file format in the S3 (tangLoader main/state.c), then the
board.

### 11.1 The core's engine (a26_ss)

Follows the NES register contract wherever it means the same thing, so
the S3 talks to both the same way:

| reg | |
|---|---|
| 0xD00 | write 1 open / 0 close; read status: [0] engaged, [1] this game can save (every type the core runs), [2] signature OK after the last burst, [3] invalid, [4] the last load verified and committed |
| 0xD01-0xD02 | chain bits: 1084 (machine 1042, rom_do 8, in_m 18, signature 16) |
| 0xD03 | engine version (Atari numbering, 1); the S3 keys it with the core id |
| 0xD08 | 1 save burst (rotate into the buffer), 2 load burst (buffer in), 3 commit; answers only when done |
| 0xD0C-0xD0F | ROM CRC-32 (11.3) |
| 0xD10 | effective cartridge type (bs), 0xD11 Superchip (0/1) |
| 0xD20-0xD5F | region descriptor (read only, 11.2) |
| 0x1000-0x10FF | chain buffer (256 bytes, LUT RAM as the NES) |
| 0x2000-0x287F | the machine's RAMs through port B: cartridge RAM 2 KB, then RIOT RAM 128 B (read and write; the engine handles the one-clock read latency) |

Session and commands:

- Opens only while paused (core_ctrl[1]); engaged once the machine clock
  has been still for a few clocks. While engaged the machine's ce belongs
  to the engine: a burst raises ss_en and lets through exactly 1084 of the
  ratio counter's own edges (the machine-clock spacing, section 3); `tick`
  is hidden from the video writer and the sound path holds.
- 0xD08 answers after the burst has finished (as the NES). The shell has
  one access outstanding at a time and gives up after 65,535 pixel clocks
  (1.14 ms); a burst is 1084 x ~16 = ~17,400 (0.30 ms). A burst, once
  started, always runs to the end, whatever happens on the register port
  (the S3 restarting, a close, a timeout), so a save rotation always leaves
  the machine whole. A command while a burst runs cannot arrive (one access
  at a time); a command while not engaged is answered and does nothing.
- Closing the session after saves (and opening/closing alone) leaves the
  machine exactly as it was: nothing is rebuilt, it resumes on unpause as
  if never stopped.

Loading, and when the machine may run again:

- **invalid** ([3]) is set by the first destructive operation: a write to
  the RAM window or a load burst (writing the chain buffer alone changes
  nothing in the machine). It is
  cleared only by a commit, or by the next launch (hold). Closing the
  session, unpausing and the S3 restarting do not clear it. While it is
  set the machine's clock is held whatever core_ctrl says, so a half-loaded
  machine can never run.
- The chain signature (0xC35A) proves the chain length and alignment, not
  the data. So a load is verified end to end before the commit: the S3
  writes the RAMs and the chain buffer, reads both back and compares them
  with the file, does the load burst, then a save burst (a rotation: the
  machine is unchanged) and compares the buffer with the file's chain.
  Only if all of it matched does it send commit. The engine accepts a
  commit only if a load burst happened in this session, the last burst
  left the signature right, and no RAM write came after the last load
  burst (a save burst checks the chain, not the RAMs, so it does not make
  a commit possible again); otherwise invalid stays set.
- A launch restores the signature register (during the machine's reset),
  so a bad load's leftovers cannot outlive a relaunch.
- Commit is what rebuilds presentation: capture restarts at the next
  VSYNC, the one-time alignment reruns (a26_clock's align_pend), the sound
  filter history is cleared (section 4). A failed or abandoned load
  rebuilds nothing and stays frozen; the menu says why and offers Load
  state or Reset game.

Built and proven:

- Written in VHDL, one entity around the machine (A2601top, rom_do, in_m,
  the signature, the engine, the CRC) that a2600_top.v instantiates, so
  GHDL simulates all of it.
- sim/states grows a test driven through the register port the way the
  S3 drives it, with the shell's handshake modelled (one access at a time,
  a failure if no answer within 65,535 clocks): saves at random points
  leave the machine matching an unstopped reference; a full verified load
  plus commit matches the reference; and the failure cases stay frozen
  (invalid set, clock held, nothing rebuilt): a partial RAM write, a chain
  upload cut short, a wrong signature, a close before commit, a commit
  after a RAM write, unpausing an invalid machine. Each must also be
  recoverable by a good load.
- Cost to check: the buffer, the CRC, the engine; BSRAM stays 44/46.

### 11.2 The generic format (S3) and the descriptor

**Descriptor** (0xD20, read only): "TLSD", version 1, total length, region
count (1 to 5), then per region 8 bytes: kind (1 chain, 2 register window,
3 preview), flags, core register address (16 bits), length in bytes (32
bits). The Atari's: chain at 0x1000, 136 bytes; RAMs at 0x2000, 2176
bytes; preview added in step 5.

**Which path** (fail closed):

- a valid descriptor: the generic path;
- the NES core (core id 0x02) and no "TLSD" at 0xD20: the legacy NES path,
  format 2, exactly as today;
- anything else (a read that fails, a bad magic on a non-NES core, a
  malformed descriptor, an unknown version, lengths or addresses out of
  bounds, regions overlapping): no save states for this game, with the
  reason. A failed read is never taken for "NES layout".

**Format 3** file: "TLST", one header sector, then the regions each on a
sector boundary, in descriptor order. Header: format 3, core id, engine
version, chain bits, identity (CRC-32, ROM length, cartridge type,
Superchip; the NES path keeps core_info, ROM name and size), ROM name,
time, and the region table as saved (kind, first sector, length, core
address).

A load checks before it opens a session: magic, format, core id, engine
version, chain bits, identity, the file's region table equal to the
running core's descriptor, each region within the file (no overlap, no
truncation, file size). Only then the verified load of 11.1.

Header readers learn format 3 too:

- slot scan and the web page: a slot is used if its header is format 2 or
  3 and matches the running core (format 2 only under the NES);
- the browser: today it skips files smaller than a format-2 file and reads
  a 256 x 240 preview from every file; it gets the format from the header,
  shows no picture until step 5, and launches the core named in the header
  (format 2 means NES);
- `state verify N` (load, save, compare) uses the region table, so it
  checks the Atari on the board the same way.

### 11.3 Identity, renames, finding the file

- Identity is content-based: CRC-32 (IEEE 802.3 / zlib: reflected,
  polynomial 0xEDB88320, initial value and final xor 0xFFFFFFFF) over
  exactly the file's bytes (the first media-length bytes of the stream),
  plus the length. The core computes it as the file streams in and
  latches it at release, when the load is complete; 0xD0C reads it. Not
  collision-proof, but a different ROM matching CRC and length by chance
  is not a practical risk here.
- The effective cartridge type and Superchip flag (as the core ran them,
  after detection and any override) are part of the identity: the same
  bytes run as another type are not the same machine.
- Renaming: slots are still found by the ROM's file name
  (`STATES/<name>.S1`), and the browser still launches the ROM named in
  the header from the STATES folder's parent. So a renamed ROM does not
  find its old slots on its own; if the state files are renamed with it,
  the identity check accepts them. Finding states by content (relocation)
  can come later.

### 11.1a Part 1 as built (2026-11-28)

- src/a26_machine.vhd (the entity), src/a26_clock.v (freeze, realign,
  `due`: the ratio counter's edge with ce's timing), src/a26_video.v
  (resync: the frame being captured is dropped after a commit), wired in
  a2600_top.v. The debug registers 0xB58-0xB5A are gone (the engine owns
  port B).
- The chain buffer is in block RAM, not LUT RAM: written as a plain array
  it came out as 2,048 flip-flops (logic 78%); with one write and one
  registered read port synthesis put it in a block RAM. Block RAM 45/46.
- can_run is registered before a26_clock (it reads it only at release):
  synthesis had shared its decode into a path ending at the CPU, the one
  setup violation of the first build.
- Gowin (after 11.1b): logic 12,538 (61%), registers 4,437, block RAM
  45/46; no setup or hold violations; pclk 72.2 MHz (57.6 needed), mclk
  17.4 MHz (3.6).
- Sound: a26_audio's box filter spans one output sample, so there is no
  history to clear after a load; the machine's levels are held while
  frozen (a burst moves the TIA's registers).

Proof: `zsh sim/states/run_eng.sh [MAXC [SEED]]` (tb_eng.vhd), CART as
run.sh, MUT=1..8.

- Two units, each the entity with a ROM, the DQCE and a model of
  a26_clock's ce/due (an edge due every 16 pixel clocks, ce unless paused,
  frozen or past MAXC). The reference runs from launch without a stop; the
  unit under test is driven only through the register port, through a
  model of the shell's handshake (one access at a time, a failure past
  65,535 clocks). Saves: pause, open, save burst, signature checked, buffer
  and RAMs read, close, unpause. Loads: the verified load of 11.1 (RAMs and
  buffer written and read back, load burst, save burst and buffer compared,
  commit), sometimes after a reset and a run elsewhere. Every machine clock
  the unit runs is compared with the reference. At MAXC both are saved
  through their engines and must match.
- At the first load all five failure cases run, each followed by the
  checks that the machine is invalid, does not clock when unpaused (3000
  pixel clocks) and rebuilt nothing: a partial RAM write and close, a chain
  upload cut short, a wrong signature bit, a close before commit, a RAM
  write before commit, a RAM write followed by another save burst before
  commit, and a wrong signature followed by a relaunch, after which a save
  must work (the launch restores the signature). A good load then
  recovers it.
- realign must pulse once per commit and never otherwise; the ROM's CRC-32
  must equal Python's zlib.crc32 of the file.
- Run 2026-11-28, 300,000 machine cycles per cartridge, seeds 1 and 2: all
  four cartridges PASS (seed 1: 150 saves, 13 loads, 4 after reset and
  run, 13 commits, 7 failure cases). The longest register answer is the burst, 17,353
  clocks, against the shell's 65,535.
- Broken engines that must fail, and do: (1) commit accepted after a RAM
  write, (2) a RAM write not making the machine invalid, (3) an invalid
  machine not held, (4) a load feeding the bits one place off, (5) the
  machine reading the ROM directly after a load instead of the chain's
  copy, (6) a save burst also rebuilding presentation, (7) a save burst
  making a commit possible again after a RAM write, (8) a launch not
  restoring the signature. (7) and (8) are Codex's findings of
  2026-11-28: both reproduced before the fix.
- Not covered in simulation: the real a26_clock (Verilog; the test models
  its ce/due), the video writer's resync and the realignment after a
  commit, the real shell. The board covers those (11.4).

### 11.1b Gowin's VHDL front end and port defaults (found on the board)

The first board round failed: a save burst returned all ones and broke the
signature, and then it turned out the core no longer played at all (no
frames, CPU stalled), back to the first commit that put the chain into the
machine (dd412ee). GHDL ran the same source correctly throughout. The
cause, found by simulating Gowin's own netlist (sim/netlist):

- **Gowin's VHDL synthesis does not reliably honour the connection of a
  port that has a default value.** T65's `Rdy : in std_logic := '1'` came
  out wired to the paddle-enable logic, so the CPU never stepped on a read;
  A2601top's `ss_en` and `ssm_we` (defaults `'0'`) were never connected to
  the engine, so the machine never shifted and port B never wrote. The
  pre-chain machine had the same defaults and happened to come out right.
  Fix: no port in the machine has a default any more (the save-state ports
  added in step 3, T65's Rdy/Abort_n/IRQ_n/NMI_n/SO_n/BCD_en, the TIA's
  pal/decomb), and every instantiation connects every input (A6507 now
  passes BCD_en; sim/machine's testbench the save-state ports).
- With port B's write enable really connected, Gowin inferred the RAMs as a
  true dual-port block RAM in read-before-write mode, which its place and
  route refuses. src/ramx8_mem.v now instantiates the DPB primitive in
  normal mode (a write leaves that port's output as it was, as before).
- sim/netlist/run.sh guards this: Gowin synthesizes the machine alone,
  Icarus Verilog simulates the netlist with Gowin's primitive library,
  GHDL the source, and every clock must match (400,000 clocks: PASS; with
  the old defaulted T65 it fails at clock 72, where the CPU stalled).
- build.sh now exits 1 when there is no bitstream (it reported success over
  a synthesis error once).

### 11.4 On the board

Firmware built and flashed (after checking /api/shell, not during a
game), the core built and loaded. Save, load and verify on the test
cartridge and on games of each type to hand (F8, F6, F4, E0, E7, FA, CV,
3F, DPC), saving in the menu at different moments; then the automatic
state on Exit and Continue at launch. The real shell's handshake and
timeout are exercised here.

Run 2026-11-28 (S3 firmware with format 3, the core after 11.1b):

- The game plays as before the chain: aligned, 261/262-line frames, the
  same VBLANK lines as the pre-chain core.
- `state verify` PASS (all 6 sectors after the header) on the test
  cartridge (4K), Asteroids (8K, F8) and Combat (2K); the card had no F6,
  F4, E0, E7, FA, CV, 3F or DPC games. Save about 1.0 s (core 37 ms, the
  rest the card), load 0.6 s. After each load the picture re-aligns and the
  frames are normal.
- Auto on Exit written; Continue at the next launch loads it.
- An Auto write after a failed save burst (the first, broken core) was
  refused, so no bad Auto file was written.
- NES regression: Metroid slot 1 loaded through the web page's play,
  `state verify 1` PASS over all 180 sectors (format 2 untouched).
- Browser after an S3 restart: the Atari states are listed (no picture
  yet), and choosing one launches the Atari core without the chooser and
  loads it; the web page's play does the same.
- A corrupted file (the same day, a temporary console command since
  removed: slot 1 of the test cartridge copied to the empty slot 3 with one
  RAM byte flipped; it refused to write over an existing slot): the load
  was refused ("the state file is damaged (checksum)") without opening a
  session (the engine's status kept its committed bit, which a session
  clears), the game ran on with the picture aligned, and slot 1 then
  loaded normally. Slot 3 was then saved over with a good state.
- Board tests use disposable ROMs (the test cartridge) or backed-up state
  files: Exit to menu writes Auto and verify writes slot 4.

### 11.5 Decided (2026-11-28)

- The region table described by the core, not kept per core id in the
  firmware.
- The NES left on format 2 (its code untouched); moving it later means
  giving the NES core a descriptor.
- ROM identity by content (CRC-32 and length) plus cartridge type and
  Superchip; the NES keeps core_info, name and size.

## 12. Step 5: previews (done 2026-11-29)

A save carries a picture of the screen it was taken on: shown in the
in-game Load state screen (the game's own picture path, Atari colors) and
in the loader's save-state browser (four to a page, nearest NES colors).
Acceptance: browse several slots' previews in Load state, Back, resume:
the machine state and the partly captured frame are unchanged.

### 12.1 a26_video's buffers today, and what a preview needs from them

Three SDRAM buffers with roles W (being written by the frame writer), R
(the last complete frame, published, waiting for the screen swap at line
600 when `fresh`) and D (being displayed); each has its own row count. A
pause stops the writer mid-frame, so:

- W holds a partial frame that must survive a cancelled Load state (it is
  the capture the machine resumes into);
- a completed frame may still be in R waiting for its swap, and the write
  FIFO may still be draining its last words.

### 12.2 Acquire, reserve, release (the core)

A preview session sits inside a state session (engaged, paused). Every
command on 0xD12 is answered at once; what waits for a frame boundary
shows in a status register the S3 polls (0xD13: [0] acquiring, [1]
acquired, [2] P visible, [3] switching, [4] P writable), with a bounded
timeout in the S3 (two screen frames, about 35 ms), so nothing ever holds
a register access near the shell's 65,535 clocks (1.14 ms).

1. **Acquire** (0xD12 = 1): the engine waits until the write FIFO is empty
   and no publication is pending; if R holds a fresh frame, the swap at the
   next line 600 happens (D becomes it). Then the roles are pinned (no
   swap, no publish) until release and status says acquired. D is the
   saved picture, its row count latched; R is now a spare (its frame is
   older than D, never shown again) and becomes the **preview buffer** P,
   writable. W is not touched.
2. **Read** (save, once acquired): registers 0x4000-0xD5FF give the
   picture, row x 160 + column, one byte per pixel: the TIA color index
   in bits 6:0, bit 7 zero. Rows at or past the latched row count read as 0
   (black), not SDRAM. The engine fetches each SDRAM row (40 words) on
   first touch into a row cache (160 bytes, LUT RAM: no new block RAM;
   45/46 are used) and answers from it. 0xD14 gives the row count (1-240).
3. **Show** (Load state browsing), never writing a buffer on screen:
   - P is written only while status says writable: the shell's byte stream
     at 0x500000 + offset (four bytes to an SDRAM word, through the write
     port the FIFO uses, idle while pinned); 0xD16 takes the row count.
     Stream bytes that arrive while P is not writable are dropped and
     counted (status [5], cleared by the next 0xD12 write), so a picture
     can never be half-shown.
   - 0xD12 = 3: from the next screen frame boundary after the last write
     has landed, P is displayed (status: switching, then P visible; P no
     longer writable).
   - Next slot: 0xD12 = 2 goes back to D at the next frame boundary; once
     the line reader's last read of P has finished, status says writable
     again, and only then does the S3 stream the next picture.
   - The S3 checks the picture's header block before streaming it (12.3);
     a bad one is never streamed and the screen stays black.
4. **Release** (0xD12 = 0): back to D at a frame boundary if P is shown,
   outstanding reads and writes finished, then the roles unpinned (status
   0). A load (commit) or the session closing releases the same way. W, D
   and the machine are exactly as before the acquire; P is a dead buffer
   the writer overwrites next.
- SDRAM sharing, bounded: the line reader asks once per screen line at a
  fixed point and always goes first; the engine's row fetches and P writes
  go only in the gaps (a row fetch is one SDRAM burst, a few hundred pixel
  clocks; a 512-byte block read needs at most four), so the display never
  misses a line and a register read always answers far inside the shell's
  65,535 clocks.
- Test (Icarus: a26_video + tl_sdram + an SDRAM model; the frame writer
  driven by a synthetic machine; register accesses through the shell's
  handshake model, 65,535-clock timeout): acquire requested just after the
  swap point and with the FIFO still draining (answered at once, acquired
  within two frames, the saved picture one whole frame); read back a frame
  exactly, rows past the count black; stream a picture and see it scanned
  out only after its last write, from a frame boundary, never torn; stream
  bytes while P is visible (dropped and counted, screen unchanged); rapid
  slot changes while P is displayed; Back and resume during each
  transition; uploads cut short; maximum preview traffic during scan-out
  with no missed line; after release and resume, W's partial frame and D
  unchanged and the next published frame correct. Then the board.

### 12.2a The core as built (2026-11-28; on the board 2026-11-29)

- src/a26_video.v holds the previews (registers 0xD12-0xD16 and the
  window 0x4000-0xD5FF answered there, the stream at 0x500000);
  a26_machine.vhd leaves 0xD12-0xD1F to it, tells it when a session is
  engaged, and publishes descriptor version 2 (the preview entry: 0x4000,
  38,400 bytes, 160 wide, 240 rows, stream 0x500000, palette 1).
- Found in simulation: a single held word for the stream overflowed when a
  line-reader burst and a refresh held the write port; gathered words now
  wait in a 4-entry queue. 0xD12 = 3 is accepted while the last word is
  still landing (the switch itself waits for it).
- From Codex's review: the row cache is invalidated at every acquire and
  release; the display takes P only under the same last-write condition
  the state machine uses; `pv_hold` keeps the machine's clock stopped until
  the previews are released (a26_clock's freeze is the engine's OR it), so
  closing the session or resuming at once cannot run the machine while
  the roles are pinned.
- The row cache and the queue are forced into LUT RAM (`syn_ramstyle`):
  left to itself synthesis took the last block RAM.
- Gowin: logic 64%, registers 30%, block RAM 45/46; no violations; pclk
  67.0 MHz (57.6 needed).
- sim/video TEST 8 (Icarus, a26_video + tl_sdram + the SDRAM model, the
  shell's handshake modelled): PASS. Acquire with a fresh frame pending and
  just after the swap point; the picture read back exactly (0 bad, longest
  register answer 211 clocks); pictures shown whole (never torn) only after
  their last write; bytes while P is shown refused; slot changes, Back
  mid-switch, an upload cut short; release and resume with W and D
  unchanged in SDRAM; the session closed and the game resumed at once while
  P is shown and while switching: the machine held until released (about
  one frame), W and D unchanged, the next frames whole. Tests 1-7 still
  pass.

### 12.3 File, descriptor and the S3 (as built, on the board 2026-11-29)

The preview is part of the platform's format 3, described by the core so
the loader needs nothing per core (tangLoader docs/STATES.md "Format 3"):

- Descriptor version 2 adds two entries: the preview (kind 3: read window
  0x4000, 38,400 bytes, 160 wide, 240 rows at most, stream 0x500000, 7
  index bits) and its palette (kind 4: 0x3800, 512 bytes, 4 per color:
  R, G, B, 0; a2600_top.v serves it from the core's own palette).
- The file: header (version 1: a preview block with width, rows, index
  bits, where its pixels and palette sectors are, and a CRC-32 over the
  block, pixels and palette), the machine regions, the palette's sector,
  the pixels. The machine checksum keeps its meaning; a preview never
  stops a load.
- Save: the picture acquired, its palette and pixels read (the pixels for
  the checksum), the header, machine regions and palette written through
  FatFs, the pixel sectors straight from the core's window to the card (as
  the NES's SDRAM parts), released. About 2.0 s on the board (core 0.55 s,
  card 1.5 s), as the NES.
- In-game Load state: entering holds the previews; each slot change
  blacks the screen at once, checks the header's preview block, streams
  the pixels straight from the card into the spare buffer and shows it
  (a dropped byte: not shown, the screen stays black). Back releases; a
  load's commit releases too. About 0.3 s per slot.
- The loader's browser: the menu core draws any core's picture in its own
  format and palette (tangLoader fabric/menu/tl_pics.v): the S3 sets the
  picture slot's width, rows and palette mode, then streams the palette
  sector and the pixels straight from the card. A page of four Atari
  pictures: 0.92 s, as a page of NES pictures.

### 12.4 Decided

- Atari save states behave as the NES's (2026-11-29): a slot with no
  picture shows black, no extra message; pictures stream straight from the
  card, the header checked first, as the NES does.
- Previews are part of the framework: a core describes its picture and
  palette; the S3 and the menu core have no per-core picture code.
- The browser's layout (by platform, then title, then saves) is to be
  settled in a later design review; not part of this step.
