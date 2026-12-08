#!/usr/bin/env python3
"""Generate src/a26_palette.hex (NTSC, from upstream VGAColorTable.vhd) and
src/a26_msg.hex (the failure messages at registers 0xB20-0xB3F,
docs/CARTRIDGE.md "Failure messages from the core"): 16 messages x 32 bytes,
NUL-padded, at most 31 characters each."""
import re, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
src = (root / 'upstream/a2600nano/TIA/VGAColorTable.vhd').read_text()
pal = {}
for m in re.finditer(r'when X"([0-9A-Fa-f]{4})" => outColor <= x"([0-9A-Fa-f]{6})"', src):
    i = int(m.group(1), 16)
    if i < 128:
        pal[i] = m.group(2).upper()
assert len(pal) == 128
(root / 'src/a26_palette.hex').write_text('\n'.join(pal[i] for i in range(128)) + '\n')

# message ids: must match a2600_top.v msg_id
msgs = ['', 'No file length was given', 'File too large (max 64 KB)', '3F carts over 8 KB unsupported']
msgs += [f'{t} carts are not supported' for t in ['AR', '3E', 'SB', 'WD', 'EF', 'DPC+', 'CTY', 'CDF']]
msgs += [''] * (12 - len(msgs))
msgs += ["File size doesn't fit "]  # 12: the core appends the type's name (src/a26_types.hex) from byte 22
msgs += [''] * (16 - len(msgs))
out = []
for m in msgs:
    assert len(m) <= 31 and all(0x20 <= ord(c) <= 0x7E for c in m), m
    b = m.encode() + bytes(32 - len(m))
    out += [f'{x:02X}' for x in b]
(root / 'src/a26_msg.hex').write_text('\n'.join(out) + '\n')
# 12's type names, by the detector's code (upstream detect2600.sv BANK00 ..);
# 22 + name + NUL fits 31 characters
types = ['4K', 'F8', 'F6', 'FE', 'E0', '3F', 'F4', 'DPC', 'FA', 'CV', '2K', 'UA', 'E7', 'F0', '32in1', '']
tb = []
for t in types:
    assert len(t) <= 7 and 22 + len(t) <= 31
    tb += [f'{x:02X}' for x in t.encode() + bytes(8 - len(t))]
(root / 'src/a26_types.hex').write_text('\n'.join(tb) + '\n')
print('palette 128, messages', sum(1 for m in msgs if m), ', type names', sum(1 for t in types if t))
