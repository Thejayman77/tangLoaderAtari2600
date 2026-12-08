#!/usr/bin/env python3
"""A26TEST.A26: the tangLoader Atari core's own test cartridge (4 KB, NTSC,
262 lines). Original code, written for this project.

Picture (192 lines after 3 VSYNC + 37 VBLANK lines; 30 overscan lines):
   2 lines   white, full width: the 160 captured columns, edge to edge
 128 lines   colour stripes: every palette entry, hue 0-15 x luminance 0-7
   2 lines   white, full width
  40 lines   sprites: yellow moves right one TIA pixel every frame
             (smoothness: any repeated or dropped frame shows as a jerk);
             the second follows player 1's joystick left/right, red while
             fire is held (which also plays a tone); the background turns
             red while Game Reset (Start) is held
  16 lines   switch indicators, green blocks, left to right:
             Reset, Select, Color, Left diff A, Right diff A, Fire, Right, Left
             (first 8 lines the odd ones, last 8 the even ones)
   4 lines   black
Run: python3 a26test.py [out.a26]  (checks the timing in the emulator first)."""
import sys, pathlib
from asm import Asm, Emu

VSYNC, VBLANK, WSYNC = 0x00, 0x01, 0x02
COLUP0, COLUP1, COLUPF, COLUBK, CTRLPF = 0x06, 0x07, 0x08, 0x09, 0x0A
PF0, PF1, PF2, RESP0, AUDC0, AUDF0, AUDV0 = 0x0D, 0x0E, 0x0F, 0x10, 0x15, 0x17, 0x19
GRP0, GRP1, HMP0, HMOVE, INPT4 = 0x1B, 0x1C, 0x20, 0x2A, 0x0C
SWCHA, SWCHB, INTIM, TIM64T = 0x280, 0x282, 0x284, 0x296
X0, X1, IND, BGC, TMP = 0x80, 0x81, 0x82, 0x83, 0x84

a = Asm()
L = a.label
def o(*args): a.op(*args)
uid = [0]
def new(p):
    uid[0] += 1; return f'{p}{uid[0]}'
def lines(n):                     # n blank lines (n >= 2): one WSYNC each
    l = new('ln'); o('ldx', '#', n); L(l); o('sta', 'zp', WSYNC); o('dex'); o('bne', 'rel', l)

L('start')
o('sei'); o('cld'); o('ldx', '#', 0); o('txa'); o('tay')
L('clear'); o('dex'); o('txs'); o('pha'); o('bne', 'rel', 'clear')    # zero TIA, RIOT RAM; SP = $FF
o('lda', '#', 76); o('sta', 'zp', X1)
o('lda', '#', 0x1E); o('sta', 'zp', COLUP0)

L('frame')
# --- VSYNC: 3 lines, starting at the beginning of a line
o('lda', '#', 2); o('sta', 'zp', WSYNC); o('sta', 'zp', VBLANK); o('sta', 'zp', VSYNC)
o('sta', 'zp', WSYNC); o('sta', 'zp', WSYNC); o('sta', 'zp', WSYNC)
o('lda', '#', 0); o('sta', 'zp', VSYNC)
# --- VBLANK: 37 lines, timed by the RIOT
o('lda', '#', 44); o('sta', 'abs', TIM64T)
# auto sprite: one pixel per frame, 0..159
o('inc', 'zp', X0); o('lda', 'zp', X0); o('cmp', '#', 160); o('bcc', 'rel', 'x0ok'); o('lda', '#', 0); o('sta', 'zp', X0)
L('x0ok')
# joystick 1 left/right moves the second sprite
o('lda', 'abs', SWCHA); o('and', '#', 0x80); o('bne', 'rel', 'noright')
o('lda', 'zp', X1); o('cmp', '#', 152); o('bcs', 'rel', 'noright'); o('inc', 'zp', X1)
L('noright')
o('lda', 'abs', SWCHA); o('and', '#', 0x40); o('bne', 'rel', 'noleft')
o('lda', 'zp', X1); o('beq', 'rel', 'noleft'); o('dec', 'zp', X1)
L('noleft')
# fire: tone and colour
o('lda', 'zp', INPT4); o('bmi', 'rel', 'nofire')
o('lda', '#', 10); o('sta', 'zp', AUDV0); o('lda', '#', 4); o('sta', 'zp', AUDC0)
o('lda', 'zp', X1); o('lsr', 'acc'); o('lsr', 'acc'); o('lsr', 'acc'); o('sta', 'zp', AUDF0)
o('lda', '#', 0x46); o('sta', 'zp', COLUP1); o('jmp', 'abs', 'firedone')
L('nofire')
o('lda', '#', 0); o('sta', 'zp', AUDV0); o('lda', '#', 0xC6); o('sta', 'zp', COLUP1)
L('firedone')
# indicators: (address, mask, set when the masked bits are zero?, bit)
o('lda', '#', 0); o('sta', 'zp', IND)
for addr, mask, when_zero, bit in [(SWCHB, 0x01, True, 0x80), (SWCHB, 0x02, True, 0x40), (SWCHB, 0x08, False, 0x20),
                                   (SWCHB, 0x40, False, 0x10), (SWCHB, 0x80, False, 0x08), (INPT4, 0x80, True, 0x04),
                                   (SWCHA, 0x80, True, 0x02), (SWCHA, 0x40, True, 0x01)]:
    skip = new('ind')
    o('lda', 'abs' if addr > 0xFF else 'zp', addr); o('and', '#', mask)
    o('bne' if when_zero else 'beq', 'rel', skip)
    o('lda', 'zp', IND); o('ora', '#', bit); o('sta', 'zp', IND)
    L(skip)
# background of the sprite area: red while Game Reset is held
o('lda', '#', 0x02); o('sta', 'zp', BGC)
o('lda', 'abs', SWCHB); o('and', '#', 0x01); o('bne', 'rel', 'bgok'); o('lda', '#', 0x44); o('sta', 'zp', BGC)
L('bgok')
# position both sprites
o('lda', 'zp', X0); o('ldx', '#', 0); o('jsr', 'abs', 'posobj')
o('lda', 'zp', X1); o('ldx', '#', 1); o('jsr', 'abs', 'posobj')
o('sta', 'zp', WSYNC); o('sta', 'zp', HMOVE)
# full-width white for the first two picture lines
o('lda', '#', 0x0E); o('sta', 'zp', COLUPF); o('lda', '#', 0xFF)
o('sta', 'zp', PF0); o('sta', 'zp', PF1); o('sta', 'zp', PF2)
o('lda', '#', 0); o('sta', 'zp', COLUBK); o('sta', 'zp', CTRLPF)
L('vbwait'); o('lda', 'abs', INTIM); o('bne', 'rel', 'vbwait')
o('sta', 'zp', WSYNC); o('sta', 'zp', VBLANK)                  # A = 0: picture starts (line 40)

# --- picture, 192 lines
o('sta', 'zp', WSYNC)                                          # line 0 (white)
o('sta', 'zp', WSYNC)                                          # line 1 (white)
o('lda', '#', 0); o('sta', 'zp', PF0); o('sta', 'zp', PF1); o('sta', 'zp', PF2)
o('ldy', '#', 0)
L('stripe')                                                    # lines 2-129
o('tya'); o('asl', 'acc'); o('sta', 'zp', COLUBK); o('iny'); o('sta', 'zp', WSYNC)
o('cpy', '#', 128); o('bne', 'rel', 'stripe')
o('lda', '#', 0); o('sta', 'zp', COLUBK); o('lda', '#', 0xFF)  # lines 130-131: white
o('sta', 'zp', PF0); o('sta', 'zp', PF1); o('sta', 'zp', PF2)
o('sta', 'zp', WSYNC); o('sta', 'zp', WSYNC)
o('lda', '#', 0); o('sta', 'zp', PF0); o('sta', 'zp', PF1); o('sta', 'zp', PF2)
o('lda', 'zp', BGC); o('sta', 'zp', COLUBK)
lines(8)                                                       # 132-139
o('lda', '#', 0xFF); o('sta', 'zp', GRP0); lines(8)            # 140-147 yellow
o('lda', '#', 0); o('sta', 'zp', GRP0); lines(8)               # 148-155
o('lda', '#', 0xFF); o('sta', 'zp', GRP1); lines(8)            # 156-163 joystick sprite
o('lda', '#', 0); o('sta', 'zp', GRP1); lines(8)               # 164-171
o('lda', '#', 0); o('sta', 'zp', COLUBK); o('lda', '#', 0xC8); o('sta', 'zp', COLUPF)
o('lda', 'zp', IND); o('and', '#', 0xAA); o('sta', 'zp', PF1); lines(8)   # 172-179
o('lda', 'zp', IND); o('and', '#', 0x55); o('sta', 'zp', PF1); lines(8)   # 180-187
o('lda', '#', 0); o('sta', 'zp', PF1); lines(4)                # 188-191

# --- overscan, 30 lines
o('lda', '#', 2); o('sta', 'zp', VBLANK)
o('lda', '#', 35); o('sta', 'abs', TIM64T)
L('oswait'); o('lda', 'abs', INTIM); o('bne', 'rel', 'oswait')
o('jmp', 'abs', 'frame')

# position object X at pixel A (one line, ends mid-line; HMOVE after)
L('posobj')
o('sta', 'zp', WSYNC); o('sec')
L('div'); o('sbc', '#', 15); o('bcs', 'rel', 'div')
o('eor', '#', 7); o('asl', 'acc'); o('asl', 'acc'); o('asl', 'acc'); o('asl', 'acc')
o('sta', 'zpx', HMP0); o('sta', 'zpx', RESP0)
o('rts')

img = a.build()

# --- check in the emulator: idle, then every input held
ok = True
for name, kw in [('idle', {}), ('inputs held', dict(swcha=0x3F, swchb=0xC8, inpt4=0x00))]:
    e = Emu(img, **kw)
    fl = e.run_frames(20)
    vb = (sorted(set(e.vb_off[2:])), sorted(set(e.vb_on[2:])))
    print(f'{name}: frames of {sorted(set(fl))} lines, picture lines {vb[0]}-{vb[1]}, picture writes outside hblank: {len(e.bad)}'
          + (f', tone volume {e.audv0}' if kw else ''))
    for b in e.bad[:5]:
        print('  ', b)
    ok &= vb == ([40], [232])
    ok &= set(fl) == {262} and not e.bad and (e.audv0 == 10 if kw else e.audv0 == 0)
    if kw:
        ok &= e.ram[IND & 0x7F] == 0xFF
        print(f'  indicators {e.ram[IND & 0x7F]:08b} (all on expected)')
if not ok:
    sys.exit('timing check FAILED')
out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else 'A26TEST.A26')
out.write_bytes(img)
print(f'wrote {out} ({len(img)} bytes)')
