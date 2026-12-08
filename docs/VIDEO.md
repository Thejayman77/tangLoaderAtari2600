# Video, clocks and sound

Design for review (2026-11-26). Built so far: the measurements in
docs/MEMORY_BUDGET.md and the display-mode test in experiments/vmode.
**Decision** marks what is still open; **Verify** marks a check the build
must pass.

## The problem

The 2600 has no fixed frame. The TIA draws lines of 228 colour clocks (68
blanking + 160 visible) at 3.579545 MHz (63.69 us, 15.70 kHz), and the game
decides when a frame ends by pulsing VSYNC. Nearly every game keeps to the
standard NTSC frame of 262 lines, **59.922751 Hz**; some use other counts,
always or on particular screens, and some lose sync for a moment during
loads or transitions.

The V1 reference display is the enclosure's native 1024x600 HDMI panel.
The output has a fixed frame length. Standard 262-line Atari games keep
one machine frame per screen frame, avoiding periodic frame repeats.

## V1 display mode: 1502 x 640, 59.920107 Hz

Updated 2026-12-07; supersedes the development monitor's 1538x625 mode.

| | value |
|---|---|
| pixel clock | 57.6 MHz |
| per line | 1502 clocks: 1024 visible, 160 front porch, 136 negative sync, 182 back porch |
| per frame | 640 lines, 600 visible |
| vertical sync | positive from x1184 on line 602 to x1184 on line 608; both transitions on horizontal sync's leading edge |
| frame rate | 57,600,000 / (1502 x 640) = **59.920107 Hz** |
| against a real 262-line frame | approximately **-44.1 ppm** (0.0044% slow) |

The original 1538x625 mode was -12.9 ppm. This small clock-rate change
applies equally to gameplay and sound. The active resolution, palette,
scaling choices and sync/output pipeline latency are unchanged.

Startup uses the shared independent 27 MHz PLL lock qualifier and
coordinated pixel/48 MHz resets (tangLoader docs/CLOCK_RESET.md). Both sides
of the USB input handoff, hotkey state and shell menu latch reset explicitly.

## The machine clock, locked to the screen

Facts from the upstream source (upstream/a2600nano):

- Everything in the machine (T65 CPU, RIOT, TIA counters and sound,
  cartridge logic, paddles) runs on one clock, `clk`, at the colour-clock
  rate. The CPU's phases are enables made inside the TIA (ph0_en, ph2_en).
- `vid_clk` only clocks the TIA's RGB colour table. We take the 7-bit
  colour index instead (O_COLU, the one edit to an upstream file,
  upstream/a2600nano/PROVENANCE.md) and look up the palette on the output
  side, so `vid_clk` is unused.
- RDY (WSYNC) stalls the CPU by gating its clock enable on read cycles
  (A6507.vhd, upstream/a2600nano/PROVENANCE.md). Through T65's own Rdy
  input the CPU never stalled on hardware, which made every frame too short
  for the frame buffer to accept, so the screen stayed black.
- Upstream's `pause` input only drops the CPU's RDY; the TIA, the RIOT timer
  and the sound keep running. We do not use it.

The machine clock is the pixel clock gated by Gowin's glitch-free clock
enable (`DQCE`). The enable comes from a ratio counter: add 7,467 per pixel
clock, and when the sum reaches 120,160, subtract it and give one machine
edge. That is exactly **59,736 machine edges (228 x 262) per screen frame**
of 961,280 pixel clocks, one edge every 16 or 17 pixel clocks, an average of
3,579,387.5 Hz. The counter's state returns to the same value every screen
frame, so the edges fall on the same pixel clocks in every frame.

So a 262-line game draws exactly one frame per screen frame, and its frames
keep the same position against the screen for as long as it runs: each one
is shown exactly once, at the real speed to within 44.1 ppm, with no repeats
and no drops. Sound pitch is off by the same 44.1 ppm (about 0.08 cents).

Games with other frame lengths run at the same exact machine speed; their
frames drift against the screen and are repeated or dropped as needed (the
frame buffers below, "Other frame lengths").

- **Pause** (in-game menu, save states) holds the enable low: every
  flip-flop in the machine stops at once, TIA, RIOT timer, sound and
  cartridge included, and continues exactly where it was.
- The ratio counter keeps counting during pause and during hold, so the
  edge pattern's position against the screen is never disturbed by them;
  only the game's own frame phase moves (see "Phase" below).

### Reset needs the clock running

Upstream samples `rst` only on ph0_en (once per CPU cycle, every 3 machine
clocks); the bank logic resets on those clocks, and the T65 lets go of reset
two clocks after it is released. The TIA and the RIOT have no reset (as on
the real console: the game clears them). A stopped clock therefore cannot
reset anything, and "machine in reset, clock stopped" is a sequence, not a
state:

1. **Hold rises** (core_ctrl[0]): reset is asserted; the machine clock keeps
   running for 64 machine clocks (about 18 us, 21 CPU cycles), then stops.
   The file loads with the clock stopped.
2. **Release** (core_ctrl[0] falls): the cartridge type and the can-run
   decision are latched first (docs/CARTRIDGE.md). If the core can run the
   file, the clock restarts with reset still asserted for 64 machine clocks,
   then reset is released on a machine clock. The S3 reads status 20 ms
   later, long after this.
3. **Pause** only gates the clock; it never touches reset. A hold that
   arrives while paused overrides the pause for step 1's 64 clocks.

Upstream's 32-in-1 multicart steps to its next game on each rising edge of
reset (banks32), so on that cartridge Reset game selects the next game, as
on the real cartridge.

## Frame buffers in SDRAM, and who owns them

Three buffers, F0..F2, each 160 x 240 colour indices (7 bits stored as
bytes, 37.5 KB a buffer), in the Nano's SDRAM. At any moment each buffer has
exactly one role:

| role | owner | meaning |
|---|---|---|
| W | the machine | being drawn now |
| R | nobody | the newest complete frame, not yet shown |
| D | the screen | being shown now |

The roles are always a permutation of the three buffers (a 2-bit index
each, in one register block in the pixel-clock domain; the machine clock is
the gated pixel clock, so this block has no clock crossing). With each
buffer it keeps a **row count**: how many of its 240 rows the frame wrote.

### Rules, with the SDRAM's real transactions

- **The machine writes only W.** Pixel bytes go through a short write FIFO
  to the SDRAM controller, each entry carrying its buffer index and address.
- **A frame is complete when its writes have landed**, not when VSYNC
  arrives: at the end of a frame (below) the core waits until the FIFO has
  drained and the controller has acknowledged the last write, then
  publishes: swap W and R, store the row count with the new R, set `fresh`.
  If `fresh` was already set, the frame in R was never shown: a dropped
  frame. The drain takes a few microseconds; the next frame's first
  captured row is at least 3 TIA lines (190 us) later, so the machine never
  writes before the publish. **Verify:** a simulation assertion that no
  write for the next frame enters the FIFO before the publish.
- **The screen reads only D.** At the start of the screen's vertical blank
  (line 600), if `fresh` is set the screen swaps D and R and clears `fresh`;
  otherwise it keeps D (a repeated frame). The reader latches D's index and
  row count at that moment and tags every read request with that index, so
  a read or prefetch still in flight across a swap keeps reading the buffer
  it was issued for. The first prefetch for the next screen frame is issued
  after the swap.
- **Rows the frame did not write** (a short frame, or a window running past
  the frame's end) show black: the reader returns colour 0 for rows at or
  beyond the buffer's row count. Nothing has to be cleared.
- **Initialization**: at hold, all three row counts are set to 0, so the
  screen shows black until the first frame is published; the SDRAM is never
  cleared. The controller's power-up sequence (wait, precharge, refresh,
  mode register) finishes within a millisecond of configuration, long
  before the S3 has streamed a file; the core does not release the machine
  before it has finished.
- Both swaps happen in the same clock domain. If both fall on the same
  clock, the machine's publish goes first, then the screen's.

What this gives, by construction:

- The machine writes only W, the screen reads only D, and W != D: no frame
  is shown while it is being drawn, and no shown frame mixes two frames.
- The machine never waits for the screen; its timing is never disturbed.
- Pause: the machine stops inside W; the screen keeps showing D under the
  in-game menu. Save-state previews come from D.

### End of a frame

- VSYNC rising ends a frame.
- A frame shorter than 200 lines is not published (a sync glitch would
  otherwise flash a fragment): the machine keeps drawing into the same W.
- A frame with no VSYNC for 320 lines is ended anyway (some games stop
  VSYNC while loading or between screens), so the picture keeps updating
  instead of freezing.

### Other frame lengths

A game whose frames are N lines long runs at 59.92 x 262 / N Hz: 270 lines
gives 58.15 Hz (a repeat about every 0.6 s), 250 lines 62.80 Hz (about 2.9
drops a second). The buffers handle any length without tearing; this is
the defined fallback, and these games look as they would on any fixed-rate
display. A frame-length counter (last published length) is readable for the
console and for testing.

### Phase and latency

A real 2600 on a CRT shows each line as it is generated. Here a whole frame
is collected first, then shown, so every pixel reaches the screen at least
one frame (16.7 ms) later than on a CRT, plus the wait from the publish to
the screen's next vertical blank. With the clock locked, that wait is fixed
for the whole session by where the game's first VSYNC happened to fall:
anywhere from 0 to 16.7 ms.

The core **aligns once**. At the first VSYNC after release
that ends a frame of a valid length, hold the machine clock until the
screen reaches line 580: 20 screen lines (0.522 ms, about 8.2 TIA lines)
before its vertical blank. That happens
during the game's start-up frames (black in practically every game);
afterwards a 262-line game publishes about 0.52 ms before each swap for as long
as it runs, and the 8 lines of margin absorb games whose VSYNC moves by a
few lines. Never repeated, since every later alignment would be a visible
hitch.

What that gives, computed for the default 640 x 480 scaling (the window's
row 0 is on screen line 60; a screen line is 26.076 us, the vertical blank
40 lines, 1.043 ms):

| from the publish to | time |
|---|---|
| the screen's swap (line 600) | 0.52 ms (the margin) |
| the first visible screen line | 1.56 ms |
| the window's row 0 on screen (line 60) | **3.13 ms** |

Against a CRT, which shows each TIA line as it is drawn: window row k is
drawn (246 - k) TIA lines before the frame ends and shown 3.13 ms + 2k
screen lines after it, so it appears **16.0 ms (bottom row) to 18.8 ms
(top row) later than on a CRT**: one frame's collection plus about 1.5 ms.
Fill 4:3 starts the window at screen line 0, 1.6 ms sooner.

Acceptance criteria, with these endpoints:

- **No queue**: the screen always takes the newest complete frame (R is
  replaced, never queued). By construction above.
- **Measured endpoint**: a debug counter in pixel clocks from the publish
  to the first pixel of the window's row 0 leaving the reader, readable
  through a debug register. For a 262-line game after alignment: at most
  3.2 ms with the default scaling, and the same value every frame. For any
  game: never more than one screen frame plus that 3.13 ms (19.9 ms).
- **Verify** the alignment on games with slow start-up (long black boot,
  title music from the first frame): that the one hold happens on a black
  frame. The hold also stops the sound for up to 16.7 ms once; that it is
  not heard is a listening test, not a claim.

Racing the beam (showing W while it is drawn, a few rows behind the TIA)
would remove the collection frame as well; the rates are locked, so it is
possible, but it gives up the no-tear guarantee for games with other frame
lengths. Not planned; noted as the next step if the latency is felt.

## Capture window (what part of the TIA output is kept)

- Across: the 160 visible colour clocks of every line (after the 68 of
  horizontal blank). Fixed by the TIA's own horizontal counter.
- Down: 240 lines. A standard frame has 3 VSYNC + 37 VBLANK + 192 picture
  + 30 overscan lines; games move the picture by changing those counts, and
  some draw more than 192 lines (up to about 228).
- Where the 240 start: from timing, never from picture content (black is
  legitimate picture, so content-based centring would move the screen
  between scenes). The game marks its picture with VBLANK: the machine
  records, per frame, the first and the last line after VSYNC on which
  VBLANK is off. At startup, three consecutive valid frames with the same
  span establish the initial centre (clamped to the frame). Later changes
  retain the existing roughly half-second stability filter (30 matching
  comparisons after the first frame of a new span). Short invalid frames
  break confirmation. For games whose span keeps changing, the window
  stays where it is. Default before any measurement: line 16 after VSYNC
  starts, which centres the standard picture (lines 40-231).
- Initial acquisition is separate from later jitter suppression. Previously
  both waited roughly half a second. Continue could pause Megamania before
  that initial wait ended: dismissing its already-centered saved preview
  returned to a line-16 live frame, then Auto changed to line 20. A retained
  hardware trace captured three displayed frames at 16 before the change
  to 20, with the visible-span start unchanged at 44. This is a capture
  position transition, not evidence of HDMI timing movement.
- `sim/auto/run.sh` checks three-frame acquisition, unstable and invalid
  spans, later hysteresis, and fixed positioning. Video case 9 checks the
  actual displayed pixels through centered-preview dismissal before the
  former startup wait expired; the old writer fails this regression.
  This does not guarantee identical positions between every saved preview
  and every fresh game scene: their VBLANK spans and saved options may differ.
- **Changes only at frame boundaries**: the window start is latched at each
  frame's VSYNC and used for every write of that frame, so each buffer is
  one consistent picture; a move shows as one clean jump between two
  frames, never a split frame.
- Override, a core option (tl_coreopt):
  `Vertical pos=Auto,Std,-8,-4,+4,+8`. Std is the fixed line-16 window with
  no automatic moves; the others are fixed offsets from Std in lines
  (negative moves the picture up). For the game where Auto picks badly or
  moves at a bad moment.
- **Verify** on a set of games whose title and gameplay screens differ
  (VBLANK span logged per frame through a debug register): that Auto moves
  at most once at such a transition, never oscillates, and keeps the whole
  gameplay picture inside the window. If a common game fails, Std becomes
  the default.
- PAL (312 lines, 288 visible): out of scope (NTSC only). A PAL ROM
  would run (the buffers handle its 50 Hz) but with the wrong colours, its
  picture cropped and frames repeated; it is not supported.

## Scaling and aspect

The capture window (160 x 240) and the game's picture inside it (often
160 x 192) are different things; scaling works on the window, so a
192-line game shows a black band above and below its picture, as on a TV.

- Default: 4x across, 2x down: the window becomes 640 x 480, which is 4:3,
  every source pixel the same size (a TIA pixel shows as 4 x 2, the 2:1
  shape it has on a 4:3 TV within a few percent). Centred on the 1024 x 600
  screen.
- Fill 4:3 (register 0xB00 bit 0, the platform's Picture option): 5x across,
  2.5x down: 800 x 600, rows blended 2 / 1 / 2 as the NES core does
  (Smooth) or 3 / 2 rows (Sharp, bit 1).
- Stretch (bit 2): the full 1024 width at 6.4x (blended, or nearest with
  Sharp).
- Smooth, as built: the scaler (src/a26_video.v) hands out four colour
  indexes, (row, col), (row, col+1), (row+1, col), (row+1, col+1), with
  the next column's share in quarters and a flag for half the next row;
  src/a26_blend.v looks all four up (palette in LUTs) and mixes them
  bilinearly in RGB, 3 clocks. The middle line of each five is half and
  half (exact); in Stretch a pixel that straddles two columns takes the
  next column's share of its width (1/5 to 4/5, rounded to quarters: 1, 2,
  2, 3, so within 0.1 of exact). The neighbouring column is in the same
  line-buffer word except after a word's last pixel, so a small side
  buffer keeps each word's first pixel. A blend line needs the next row
  early, so the reader fetches each line's last row one line ahead.
  sim/video test 5 checks all four samples and both weights in every mode;
  tests 6 and 7 (a vertical edge, a checkerboard) check the final RGB
  against an exact area-weighted mix computed in the testbench, and that
  the edge is identical on every row. Measured worst difference: 12 of
  255 on the edge, 24 on the checkerboard (a 2/5 share shown as 1/2, the 0.1
  rounding above, across a full colour step; the test allows 26).
- Hide overscan (bit 3): blanks the 8 outer lines and columns of the window.

## Reading frames out of SDRAM

Each source row is shown on 2 (or 2.5) screen lines. While the screen shows
row r from a line buffer in BSRAM, row r + 1 is read from D into the other
half (two rows x 160 bytes: 1 BSRAM). Traffic: writes 3.58 M bytes/s, reads
about 4.6 M bytes/s (160 bytes x 480 lines x 60), both in bursts: a few
percent of what the 32-bit SDRAM can move.

The SDRAM controller is a new platform block (fabric/sdram); the NES core's
controller (tangLoaderNES src/sdram_nes.v: 123 registers, 1146 LUTs) is the
reference. Plan: run it on the 57.6 MHz pixel clock, so the machine, the
buffer roles, the controller and the reader are all one clock domain and the
frame path has no clock crossing. **Verify** that the controller and the
SDRAM pins meet timing at 57.6 MHz with the clock-phase arrangement the NES
core uses; if they cannot, the fallback is the controller on its own clock
with an asynchronous FIFO each way (gray-coded pointers), and the crossing
verified like the sound's below.

## Sound

- The TIA's two channels are 4-bit levels (AUD0/AUD1 volume, gated by the
  channel output), changing on machine clocks. Their sum (5 bits) is the
  mono signal.
- **Resampling**: in the pixel-clock domain, the sum is accumulated every
  pixel clock (a box filter over each output sample's period). This
  reduces, not removes, the aliasing of the TIA's ~31.4 kHz updates and the
  machine's 16/17-clock edge jitter into the 46.875 kHz output; whether a
  better filter is needed is measured (below).
- **Coherent transfer**: the output block (tl_audio_out, clk48 domain)
  requests each sample with frame_start. That request crosses to the pixel
  clock as a toggle; there the accumulated sum is divided by its count into
  a 16-bit sample, written to a holding register, and a toggle sent back;
  clk48 copies the holding register only after it sees the toggle through
  two flip-flops. The 16 bits are stable for the whole copy, so the sample
  is never mixed from two values. (The budget skeleton passes the 5-bit mix
  through a plain two-flop synchroniser; the core must not.)
- **Independent of video**: sound comes from the machine, never from the
  frames, so a repeated or dropped frame does nothing to it.
- **Pause and resume**: while the clock is held, the TIA's output holds its
  last level and the box filter keeps producing it, so there is no step in
  the samples at either edge. The sound itself still stops abruptly (a
  tone becomes a constant), which may be heard; the master volume's 1 ms
  ramp (tl_audio_out) only covers the platform's own mute and unmute.
- **Measured acceptance tests**, not claims:
  - aliasing: in simulation, the TIA playing pure tones across its range,
    the 46.875 kHz output's spectrum computed; alias products at least
    40 dB below the tone, or the filter is improved;
  - pause/resume: on the board, a game with a sustained tone paused and
    resumed repeatedly by ear, and in simulation the sample stream across
    both edges checked for steps; if the stop is heard, a short fade (a
    few ms) at both edges on the output side, which does not touch the
    machine.

## Clocks, crossings, and what timing analysis must cover

| crossing | how | **Verify** |
|---|---|---|
| pixel clock -> machine (DQCE-gated pixel clock) | same source; machine edges fall on pixel-clock edges | both directions analysed by the timing tool (not left unconstrained) and met at one pixel-clock period |
| shell registers (media length, options) -> machine | written only while the machine is held | declared as such only for those registers, with the held-while-written rule checked in simulation |
| machine -> frame writer, buffer roles, SDRAM | same as the first row | as the first row |
| SDRAM controller | on the pixel clock (plan) | timing met on the pins; else the async-FIFO fallback above |
| sound, pixel clock <-> clk48 | toggle handshake, holding register | simulation with unrelated clock rates; no sample mixed from two values |
| usb, shell | platform blocks, unchanged | (already verified in the other cores) |

## Measured so far

- experiments/budget builds the whole skeleton (fabric, machine, ROM, a
  BSRAM frame buffer or a line buffer, the output path). It meets timing at
  57.6 MHz, but only just with a BSRAM frame buffer (58.05 MHz achievable,
  19 logic levels: the row x 160 address multiply). The real core pipelines
  that path.
- experiments/vmode: the display mode, above.

## Native panel validation (2026-12-07)

`sim/output/run.sh` extracts the production counter and sync pipeline from
`a2600_top.v`. It checks three complete output frames, every DE/HS/VS
position, exactly 59,736 due machine edges per frame, and 16/17-clock edge
spacing through hold/pause/freeze. Restoring only the old VS expression
fails at output position (1184,602).

The eight cases in `sim/video/run.sh` exercise the SDRAM framebuffer path,
frame-length variations, glitch rejection, scaler geometry, RGB blending
and state previews. `sim/video/run_fast.sh` runs the same benches using
Verilator's timed compiled simulator. Test 1's default first-row latency
bound is 3.2 ms for the new blanking and preserved alignment margin;
measured 180,441 pixel clocks = 3.133 ms. The output resolution remains
1024x600. Hardware acceptance is recorded in tangLoader's roadmap and
`release/audit/atari-native-reset-20261207.json`.
