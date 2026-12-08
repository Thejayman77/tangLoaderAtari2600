#!/usr/bin/env python3
"""Synthetic cartridges for the save-state proof (sim/states/run.sh), original
code written for this project. Not games: each keeps the machine's
bank-switching, cartridge RAM or DPC state changing all the time, and makes
that state visible in the picture and sound, so a save or load that loses any
of it shows up as a difference against the reference.

    python3 carts.py OUTDIR    -> f8.hex (8 KB), e7.hex (16 KB), dpc.hex (10 KB)

Every line: WSYNC, then the cartridge work below, then a 262-line frame
structure (VSYNC, lines). Exact line timing is not the point here."""
import sys, pathlib
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / 'tools' / 'testcart'))
from asm import Asm

VSYNC, WSYNC, COLUP0, COLUP1, COLUPF, COLUBK, PF0, PF1, PF2 = 0x00, 0x02, 0x06, 0x07, 0x08, 0x09, 0x0D, 0x0E, 0x0F
AUDC0, AUDF0, AUDV0, AUDV1, AUDC1, AUDF1 = 0x15, 0x17, 0x19, 0x1A, 0x16, 0x18
CNT, CNT2, TMP = 0x80, 0x81, 0x82


def frame_head(a, o, L):
    L('start')
    o('sei'); o('cld'); o('ldx', '#', 0); o('txa'); o('tay')
    L('clear'); o('dex'); o('txs'); o('pha'); o('bne', 'rel', 'clear')
    o('lda', '#', 4); o('sta', 'zp', AUDC0); o('lda', '#', 12); o('sta', 'zp', AUDC1)
    L('frame')
    o('lda', '#', 2); o('sta', 'zp', WSYNC); o('sta', 'zp', VSYNC)
    o('sta', 'zp', WSYNC); o('sta', 'zp', WSYNC); o('sta', 'zp', WSYNC)
    o('lda', '#', 0); o('sta', 'zp', VSYNC)
    o('inc', 'zp', CNT2)
    o('ldy', '#', 0)                                # 256 lines, then 3 more for VSYNC: close enough
    L('line'); o('sta', 'zp', WSYNC); o('inc', 'zp', CNT)


def frame_tail(a, o, L):
    o('dey'); o('beq', 'rel', 'fdone'); o('jmp', 'abs', 'line')
    L('fdone'); o('jmp', 'abs', 'frame')


def f8():
    """8 KB F8: the two banks hold the same code but for the background colour
    and which hotspot they hit; the bank flips every 8 lines."""
    img = b''
    for bank in (0, 1):
        a = Asm(0xF000, 4096); L = a.label
        def o(*x): a.op(*x)
        frame_head(a, o, L)
        o('lda', '#', 0x1E if bank == 0 else 0x86); o('sta', 'zp', COLUBK)
        o('lda', 'zp', CNT); o('sta', 'zp', COLUPF); o('sta', 'zp', AUDF0)
        o('and', '#', 7); o('bne', 'rel', 'nosw')
        o('lda', 'abs', 0xFFF9 if bank == 0 else 0xFFF8)
        L('nosw')
        o('lda', 'zp', CNT2); o('sta', 'zp', AUDV0)
        frame_tail(a, o, L)
        img += a.build()
    return img


def e7():
    """16 KB E7 (M-Network): ROM slices 0-6 hold patterns, read through the
    switchable window; the 256-byte RAM banks and the 1 KB RAM (slice 7 in
    the window) are written and read back into the colours."""
    img = bytearray(16384)
    for s in range(7):
        for j in range(2048):
            img[s * 2048 + j] = (s * 37 + j * 3 + (j >> 5)) & 0xFF
    a = Asm(0xFA00, 0x600); L = a.label
    def o(*x): a.op(*x)
    frame_head(a, o, L)
    o('lda', 'zp', CNT); o('and', '#', 3); o('tax')
    o('lda', 'absx', 0xFFE0)                        # ROM slice 0-3 into the window
    o('ldx', 'zp', CNT)
    o('lda', 'absx', 0xF000); o('sta', 'zp', COLUBK)
    o('lda', 'zp', CNT); o('lsr', 'acc'); o('lsr', 'acc'); o('and', '#', 3); o('tax')
    o('lda', 'absx', 0xFFE8)                        # 256-byte RAM bank 0-3
    o('ldx', 'zp', CNT)
    o('lda', 'zp', CNT2); o('sta', 'absx', 0xF800)  # write port
    o('lda', 'absx', 0xF900); o('sta', 'zp', COLUPF); o('sta', 'zp', AUDF0)
    o('lda', 'zp', CNT); o('and', '#', 15); o('bne', 'rel', 'no1k')
    o('lda', 'abs', 0xFFE7)                         # 1 KB RAM into the window
    o('lda', 'zp', CNT2); o('sta', 'absx', 0xF000)  # write port $1000-$13FF
    o('lda', 'absx', 0xF400); o('sta', 'zp', COLUP0); o('sta', 'zp', AUDV0)
    L('no1k')
    frame_tail(a, o, L)
    code = a.build()
    img[0x3A00:0x4000] = code
    return bytes(img)


def dpc():
    """10 KB DPC (Pitfall II's chip): 8 KB program as F8 (both banks the same
    code but for the background), 2 KB of display data. Data fetchers 0 and 1
    (counters, tops, bottoms, flags), the random number, and music on fetchers
    5-7 (amplitude into AUDV1; their data and flags read too)."""
    img = b''
    for bank in (0, 1):
        a = Asm(0xF100, 0xF00); L = a.label
        def o(*x): a.op(*x)
        frame_head(a, o, L)
        # once a frame (CNT2 changes): set up the fetchers and the music
        o('lda', 'zp', CNT); o('bne', 'rel', 'nosetup')
        o('lda', 'zp', CNT2); o('sta', 'abs', 0xF050)       # DF0 counter low
        o('lda', '#', 3); o('sta', 'abs', 0xF058)           # DF0 counter high
        o('lda', '#', 0xC0); o('sta', 'abs', 0xF040)        # DF0 top
        o('lda', '#', 0x40); o('sta', 'abs', 0xF048)        # DF0 bottom
        o('lda', 'zp', CNT2); o('sta', 'abs', 0xF051)       # DF1 counter low
        o('lda', '#', 5); o('sta', 'abs', 0xF059)
        o('lda', '#', 0x90); o('sta', 'abs', 0xF041); o('lda', '#', 0x10); o('sta', 'abs', 0xF049)
        for f, top, bot in ((5, 0x30, 0x12), (6, 0x51, 0x20), (7, 0x7A, 0x33)):
            o('lda', '#', top); o('sta', 'abs', 0xF040 + f); o('lda', '#', bot); o('sta', 'abs', 0xF048 + f)
        # music on fetchers 5, 6 and 7 (counter high, bit 4), one of them
        # switched off each frame in turn (frame & 3: 0 all on, 1-3 fetcher
        # 4 + it off), so reads step the counter with music off and leave it
        # with music on; tb_ss checks every case is reached
        o('lda', 'zp', CNT2); o('and', '#', 3); o('sta', 'zp', TMP)
        for f, hi in ((5, 0x15), (6, 0x13), (7, 0x16)):
            o('lda', '#', hi); o('ldx', 'zp', TMP); o('cpx', '#', f - 4); o('bne', 'rel', 'mon%d' % f)
            o('and', '#', 0x07); L('mon%d' % f); o('sta', 'abs', 0xF058 + f)
        o('lda', 'zp', CNT2); o('and', '#', 3); o('bne', 'rel', 'nosetup')
        o('sta', 'abs', 0xF070)                             # reset the random number now and then
        L('nosetup')
        o('lda', '#', 0x1E if bank == 0 else 0x86); o('sta', 'zp', PF2)
        o('lda', 'abs', 0xF008); o('sta', 'zp', COLUBK)     # DF0 data (counts down)
        o('lda', 'abs', 0xF011); o('sta', 'zp', COLUP0)     # DF1 data AND flag
        o('lda', 'abs', 0xF000); o('sta', 'zp', COLUPF)     # random
        o('lda', 'abs', 0xF004); o('sta', 'zp', AUDV1)      # music amplitude
        o('lda', 'abs', 0xF038); o('sta', 'zp', PF1)        # DF0 flag
        o('lda', 'abs', 0xF00D); o('sta', 'zp', AUDF1)      # fetcher 5 data read (steps it with music off)
        o('lda', 'abs', 0xF00E); o('sta', 'zp', AUDC1)      # fetcher 6
        o('lda', 'abs', 0xF00F); o('sta', 'zp', COLUP1)     # fetcher 7
        o('lda', 'abs', 0xF03D); o('eor', 'abs', 0xF03E); o('eor', 'abs', 0xF03F); o('sta', 'zp', PF0)  # their flags
        o('lda', 'zp', CNT); o('and', '#', 7); o('bne', 'rel', 'nosw')
        o('lda', 'abs', 0xFFF9 if bank == 0 else 0xFFF8)
        L('nosw')
        frame_tail(a, o, L)
        b = bytearray([0xFF] * 4096); b[0x100:] = a.build(); img += bytes(b)
    data = bytes(((j * 7) ^ (j >> 3)) & 0xFF for j in range(2048))
    return img + data


if __name__ == '__main__':
    out = pathlib.Path(sys.argv[1])
    for name, img in (('f8', f8()), ('e7', e7()), ('dpc', dpc())):
        (out / f'{name}.hex').write_text('\n'.join('%02x' % b for b in img))
        print(name, len(img))
