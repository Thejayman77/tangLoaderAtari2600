# tangLoader Atari 2600

The Atari 2600 core for the tangLoader platform (Tang Nano 20K + ESP32-S3),
core id 0x03. The platform (shell, USB input, in-game menu, sound, core
options, the S3 firmware) lives in ../tangLoader; how a core joins it is
../tangLoader/docs/CORE_PROTOCOL.md. This repo holds only the machine and
its wrapper.

Part of tangLoader V1.0.0 (December 2026): install it from the
[tangLoader release](https://github.com/Thejayman77/tangLoader/releases)
pack with tangLoader's `docs/INSTALL.txt`. The menu core remains
the FPGA boot default; upload this core to a nonzero loader slot and select
an Atari game through the library. Do not replace the menu's boot default.

Use `.a26` or `.bin` cartridge files you are entitled to use. Upload metadata:
System `Atari 2600`, file types `a26,bin`, database `Atari - 2600`.
See the sibling tangLoader repository's `docs/INSTALL.txt` for setup and
`docs/UPDATE.txt` for the update workflow.

- docs/VIDEO.md: machine clock, timing policy, frame-buffer ownership,
  capture window, scaling.
- docs/MEMORY_BUDGET.md: synthesized BSRAM/logic budget and what it rules
  out.
- docs/CARTRIDGE.md: file types, the load sequence, cartridge types
  supported and rejected, status and reasons, controls, save-state scope.
- upstream/a2600nano: the machine (T65, RIOT, TIA, bank switching, type
  detector) from A2600Nano, GPL-3.0; PROVENANCE.md lists the source commit
  and the recorded modifications.
- experiments/budget: the skeleton build behind MEMORY_BUDGET.md
  (`FB_BUFS=1 ROM_KB=32 zsh experiments/budget/run.sh`).

Scope (2026-11-26): NTSC only; joystick first, paddles later; the
core lists its own options (difficulty switches, Color/B&W).

License: see LICENSE and LICENSING.txt. Existing upstream GPL declarations
remain in force; the own-code declaration does not relicense them.
