# Cartridges: files, loading, types, and what the core reports

Design for review (2026-11-26). It follows the platform's load contract
(../tangLoader docs/CORE_PROTOCOL.md, "Loading a file"); this file says what
the Atari core does at each step, and specifies the two platform features
it needs (per-game options, failure messages).
ROM sizes assume frames in SDRAM (docs/MEMORY_BUDGET.md); with everything in
BSRAM the limit is 32 KB instead of 64 KB.

## Files

- Types: `a26` and `bin` (stored with the core: `fs2core.py --types a26,bin
  --db "Atari - 2600"`). `.bin` is generic; if another core also claims it,
  the menu asks which core to open it with.
- A 2600 ROM has no header: the file is the cartridge's memory, nothing
  else. Its size and contents are all there is to go on.
- ROM info: the libretro database "Atari - 2600"; the checksum is the whole
  file's CRC-32 (the S3 already returns that).
- Battery saves: none (2600 cartridges had none; the SaveKey / AtariVox
  EEPROM accessory is not supported).

## Loading, step by step (core id 0x03)

1. **Hold** (core_ctrl[0] rises): the machine is put in reset with its
   clock running for 64 machine clocks (upstream resets only on clocks;
   docs/VIDEO.md "Reset needs the clock running"), then its clock stops.
   The core clears the media length (0xB04-0xB07), the detector, its status
   bits and the frame buffers' row counts (the screen goes black).
2. **Length**: the S3 writes the exact file size to 0xB04-0xB07 and reads it
   back (platform contract). The core keeps it for steps 3-5.
3. **Stream**: the file arrives from address 0x000000 in whole sectors.
   - Bytes at addresses below the length go into the ROM (BSRAM) and
     through the detector.
   - Bytes from the length up to the end of the last sector are padding:
     ignored by both.
   - Bytes at addresses with bit 23 set are the in-game menu's text (the
     platform's convention), not ROM.
4. **Settings while held**: master volume (0x800); the core's options from
   tl_coreopt (0xEC0+), including the per-game Cart type and Cart RAM overrides below. No
   battery save.
5. **Release** (core_ctrl[0] falls): everything about the file is decided
   at this edge, from the length, the detector's result and the override:
   - the cartridge type: the override if it is not Auto, else the
     detector's, else upstream's size rule (2K, 4K, F8 8K, FA 12K, F6 16K,
     F4 32K, 32-in-1 64K);
   - whether the core can run it (below).
   If it can, the machine's clock restarts with reset still held for 64
   machine clocks, then reset is released and the game starts. If not, the
   machine stays in reset with its clock stopped.
6. **Status**, read by the S3 20 ms later:
   - bit 0 = running, bit 1 = cannot run this file (bit 1 wins; the S3 then
     brings the menu back with the reason);
   - bits 2-3 = the reason when bit 1 is set: 1 no length was given (the
     length was 0 at release, which also covers a lost length write), 2 too
     large (over 64 KB, or over the forced type's size), 3 cartridge type
     not supported; the message text at 0xB20 says more (below);
   - bits 8-12 = the cartridge type in use (the codes below), for the
     console and the web page.

Reset game repeats 1-6 with the same file. The TIA, the RIOT and its RAM
have no reset (as on the real console, the game clears them), so they keep
what the last game left; Exit and a new launch reload the whole core, so
nothing carries over between games.

## Cartridge types

Codes are upstream's (A2601top.vhd `bss`, detect2600.sv `force_bs`).

| code | type | size | upstream logic | core |
|---|---|---|---|---|
| 0 | none: by size (2K/4K) | 2-4 KB | yes | runs |
| 1 | F8 (Atari 8K) | 8 KB | yes | runs |
| 2 | F6 (Atari 16K) | 16 KB | yes | runs |
| 3 | FE (Activision) | 8 KB | yes | runs |
| 4 | E0 (Parker Bros) | 8 KB | yes | runs |
| 5 | 3F (Tigervision) | up to 8 KB here | yes (2-bit bank: 8 KB) | runs; larger files: too large |
| 6 | F4 (Atari 32K) | 32 KB | yes | runs |
| 7 | P2: DPC (Pitfall II) | 10 KB | yes | runs |
| 8 | FA (CBS RAM Plus) | 12 KB + 256 B RAM | yes | runs |
| 9 | CV (Commavid) | 2 KB + 1 KB RAM | yes | runs |
| 10 | 2K | 2 KB | yes | runs |
| 11 | UA (UA Ltd) | 8 KB | yes | runs |
| 12 | E7 (M Network) | 16 KB + 2 KB RAM | yes | runs |
| 13 | F0 (Megaboy) | 64 KB | yes | runs (needs the 64 KB ROM) |
| 14 | 32-in-1 multicart | 64 KB | yes | runs (needs the 64 KB ROM) |
| 15 | AR (Supercharger) | 6 KB RAM + BIOS | **no** (empty case) | not supported |
| 16 | 3E (Tigervision + RAM) | up to 512 KB | **no** | not supported |
| 17 | SB (Superbanking) | 128-256 KB | **no** | not supported |
| 18 | WD (Wickstead) | 8 KB | **no** | not supported |
| 19 | EF (16K + RAM option) | 16 KB | **no** | not supported |
| 20 | DPC+ (Harmony) | 32 KB + ARM code | **no** | not supported |
| 21 | CTY (Chetiry) | 32 KB | **no** | not supported |
| 22 | CDF (Harmony) | 32 KB + ARM code | **no** | not supported |

The Superchip (128 bytes of RAM on F8/F6/F4 boards) is a separate flag from
the detector (`sc`), and upstream has its RAM (1 BSRAM in the budget build).

Detection and support are separate, as Codex pointed out: the detector
knows names the machine cannot run. The core keeps a supported-types table
(the "core" column) and reports "type not supported" (status bits 1-3) for
the rest, rather than running them as something else. DPC+ and CDF in
particular are not a memory problem: the cartridge contains an ARM
coprocessor running its own code, which nothing here emulates.

## Per-game options (platform feature, built 2026-11-30)

The detector can be wrong for a particular ROM (a hack, a homebrew, a bad
dump). A fix must apply to that game only, so it is a per-game setting.
Today core options are per core (../tangLoader docs/CORE_PROTOCOL.md "Core
options"); this adds per-game ones. Agreed with Codex 2026-11-26; the
platform part is in ../tangLoader (coreopt.c, cardfs.c, the menu and the
web page), the core's in src/a26_cartsel.v (tested: sim/cartsel).

**Descriptor format, version 2.** The descriptor starts `TO2\n` instead of
`TO1\n`. Today's firmware only accepts `TO1` (coreopt.c), so a TO2 core on
old firmware shows no options rather than misreading the new syntax. TO2
adds two things:

- A line starting with `~` is a per-game option. The S3 writes its value
  before release like any other option, but saves it per game.
- An option may have up to 16 values (the register already holds 0-15).

The Atari core's descriptor (184 of the 192 bytes):

    TO2
    Left difficulty=B,A
    Right difficulty=B,A
    TV type=Color,B&W
    Vertical pos=Auto,Std,-8,-4,+4,+8
    ~Cart type=Auto,4K,2K,F8,F6,F4,FE,E0,3F,DPC,FA,CV,UA,E7,F0,32in1
    ~Cart RAM=Auto,On,Off

Each Cart type takes the file sizes below: the whole span the machine
addresses for it, since nothing mirrors a short image (the bytes past the
file's end would be the last game's). Anything else is refused with
`File size doesn't fit <type>`, message 12: the core appends the type's
name (src/a26_types.hex).

| type | size | type | size |
|---|---|---|---|
| 2K | 2 KB | FA | 12 KB |
| CV | 2-4 KB (reads 2 KB) | F6, E7 | 16 KB |
| 4K | 4 KB | F4 | 32 KB |
| F8, FE, E0, 3F, UA | 8 KB | F0, 32in1 | 64 KB |
| DPC (Pitfall II) | 10240-10496 bytes | | |

`Cart RAM` is the Superchip (128 bytes of RAM on some F8/F6/F4 boards),
which the detector reports as a separate flag (`sc`); a wrong type and a
wrong RAM guess are separate mistakes, so they are separate overrides.

**Where they are saved.** Per core and per ROM, so two cores opening the
same file do not share settings meant for the other: a small file beside
the ROM, named as battery saves are (save_paths), in an OPTS folder next to
SAVES: `<rom dir>/OPTS/NAME.Cnn`, nn = the core id in hex. One line per
per-game option, `label=value`. Written as NAME.TMP, then renamed over the
old file, as battery saves are, so a power cut leaves the old settings.
Nothing accumulates in the S3's NVS. A missing or unreadable file means
every per-game option is Auto (value 0).

**Moving or renaming a ROM**: its options stay with the old name and the
game starts on Auto again; the old file is harmless and the web page's
Options view (below) can delete it. Documented, not tracked, the same as
battery saves today.

**Defaults and validation**

- Auto (value 0) is the default; an override is a repair tool for one ROM.
- Every per-game options view has **Reset to Auto**, which deletes the file.
- Cartridge options take effect at the next launch or Reset game (the type
  is decided at release); their menu lines say "applies on restart".
- An override does not switch off checking. With an override the core
  still refuses a file that is too large for the chosen type or does not
  match its size, and a type it does not support.
- An override cannot add hardware. A ROM correctly detected as DPC+ does
  not run as F8 because Cart type says so; it crashes. The failure message
  says which case it is (below).

**Reaching them when the game will not start.** A rejected ROM goes
straight back to the loader, so the in-game menu is never available for
it. Three ways in:

- **Failed-launch screen**: when the core reports bit 1, the S3's screen
  shows the core's message and offers *Game options*, *Retry* and *Back*.
  Game options lists the per-game lines for this core and this ROM; each
  change is saved to the ROM's file at once.
- **Web page**: an Options button per ROM in the ROM library, per core when
  several cores open the file, with Reset to Auto (which deletes the file).
  A file left behind by a moved or renamed ROM is harmless and is not
  listed.
- **In-game menu**: for a ROM that runs but misbehaves, as today.

The S3 needs the core's descriptor for the first two while another core
(the menu) is loaded, so it keeps a copy: whenever it reads a descriptor at
launch (before release, so also for launches that then fail), it saves it
as `/cores/NN.desc` on its LittleFS. It moves and is deleted with the core
file, as the `.meta` file is.

## Failure messages from the core (platform feature, built 2026-11-30)

Today the S3 says "the core cannot run this file" for bit 1, and anything
more specific is coded per core id in main/menu.c (the NES mapper message).
Instead, a core may supply its own message:

- Core registers 0xB20-0xB3F: up to 31 characters, NUL-terminated.
- The S3 reads it right after the status read, **before** it reloads the
  menu core (reconfiguring the FPGA erases those registers), and copies it.
- Only printable ASCII (0x20-0x7E) up to the first NUL is accepted. If the
  registers do not answer, the first byte is NUL, or any byte is outside
  that range, the S3 shows the generic message.

The Atari core's messages, from the reason bits and the type code:

| reason | message |
|---|---|
| no length | `No file length was given` |
| over 64 KB | `File too large (max 64 KB)` |
| size does not fit the type (with an override) | `File size doesn't fit F8` |
| detected type not supported | `DPC+ carts are not supported` |

Cart type only offers types the core runs, so an unsupported type can only
come from detection. That message names the type as a missing feature;
setting Cart type helps only if detection was wrong, and the failed-launch
screen's Game options says so for every line ("Change these only if the
game was detected wrongly"), since the S3 knows nothing per core.

## Controls and the console's switches

- Joystick: pad directions and A = fire, for each player (P2's pad is
  player 2's joystick). B is the second button some homebrews read (upstream
  p1_f2), harmless otherwise.
- Game Reset and Game Select (momentary switches on the console): pad Start
  and Select.
- Left/right difficulty and Color/B&W (toggles): core options
  (`Left difficulty=B,A`, `Right difficulty=B,A`, `TV type=Color,B&W`).
- The platform hotkey is Select + Start held for a second. Pressing both
  would otherwise reach the game as Reset + Select first. The core
  (src/a26_switches.v) holds a press of Start or Select for 100 ms before
  passing it to the switches; if both are down together before it is
  delivered, nothing reaches the game until both are released. A press is
  latched, so a tap shorter than 100 ms still arrives (late), and the game
  sees every press for at least 100 ms (about 6 frames), longer if held.
  A press during a delivery opens a new window when it ends. Tested in
  sim/switches (taps, holds, the hotkey both ways, double taps).
- While the in-game menu is open, the pads are hidden from the game until
  every button is released after Resume (platform rule).
- Paddles: later (a USB paddle).

## Save states

Later, after the core runs. What a state must hold (Codex's list, from the
machine): CPU registers and its cycle position, TIA (object positions,
counters, latches, collision registers, sound generators), RIOT (RAM, timer
value, prescaler and its interrupt flag, I/O registers), the cartridge's
bank registers, and the cartridge RAM where the type has it (Superchip
128 B, FA 256 B, CV 1 KB, E7 2 KB). Small, but each piece has to be found
and captured; the NES core's single shift chain is the model, and the
platform's state.c has to become core-generic first.
