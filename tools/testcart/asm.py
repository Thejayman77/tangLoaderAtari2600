"""Minimal two-pass 6502 assembler and a small 6502/TIA timing emulator, just
enough for the tangLoader Atari core's own test cartridge (a26test.py).

Assembler: build a program as Python calls on an Asm object:
    a.label('loop'); a.op('lda', '#', 5); a.op('sta', 'zp', 0x02); a.op('bne', 'rel', 'loop')
Modes: imp, acc, '#', zp, zpx, abs, absx, absy, rel, ind.

Emulator: runs the image, counts colour clocks, implements WSYNC, VSYNC and
the RIOT timer, and reports per-frame line counts and every TIA write that
lands outside horizontal blank (so the test pattern is what it claims)."""

OPS = {
    # name: {mode: (opcode, cycles)}
    'adc': {'#': (0x69, 2), 'zp': (0x65, 3)},
    'and': {'#': (0x29, 2), 'zp': (0x25, 3)},
    'asl': {'acc': (0x0A, 2)},
    'bcc': {'rel': (0x90, 2)}, 'bcs': {'rel': (0xB0, 2)}, 'beq': {'rel': (0xF0, 2)},
    'bmi': {'rel': (0x30, 2)}, 'bne': {'rel': (0xD0, 2)}, 'bpl': {'rel': (0x10, 2)},
    'bit': {'zp': (0x24, 3), 'abs': (0x2C, 4)},
    'clc': {'imp': (0x18, 2)}, 'cld': {'imp': (0xD8, 2)}, 'sec': {'imp': (0x38, 2)}, 'sei': {'imp': (0x78, 2)},
    'cmp': {'#': (0xC9, 2), 'zp': (0xC5, 3)},
    'cpx': {'#': (0xE0, 2)}, 'cpy': {'#': (0xC0, 2)},
    'dec': {'zp': (0xC6, 5)}, 'inc': {'zp': (0xE6, 5)},
    'dex': {'imp': (0xCA, 2)}, 'dey': {'imp': (0x88, 2)}, 'inx': {'imp': (0xE8, 2)}, 'iny': {'imp': (0xC8, 2)},
    'eor': {'#': (0x49, 2), 'abs': (0x4D, 4)},
    'jmp': {'abs': (0x4C, 3)}, 'jsr': {'abs': (0x20, 6)}, 'rts': {'imp': (0x60, 6)},
    'lda': {'#': (0xA9, 2), 'zp': (0xA5, 3), 'abs': (0xAD, 4), 'absx': (0xBD, 4), 'absy': (0xB9, 4)},
    'ldx': {'#': (0xA2, 2), 'zp': (0xA6, 3)}, 'ldy': {'#': (0xA0, 2), 'zp': (0xA4, 3)},
    'lsr': {'acc': (0x4A, 2)},
    'nop': {'imp': (0xEA, 2)},
    'ora': {'#': (0x09, 2), 'zp': (0x05, 3)},
    'pha': {'imp': (0x48, 3)}, 'pla': {'imp': (0x68, 4)},
    'sbc': {'#': (0xE9, 2)},
    'sta': {'zp': (0x85, 3), 'zpx': (0x95, 4), 'abs': (0x8D, 4), 'absx': (0x9D, 5), 'absy': (0x99, 5)},
    'stx': {'zp': (0x86, 3)}, 'sty': {'zp': (0x84, 3)},
    'tax': {'imp': (0xAA, 2)}, 'tay': {'imp': (0xA8, 2)}, 'txa': {'imp': (0x8A, 2)},
    'tya': {'imp': (0x98, 2)}, 'txs': {'imp': (0x9A, 2)},
}
SIZE = {'imp': 1, 'acc': 1, '#': 2, 'zp': 2, 'zpx': 2, 'rel': 2, 'abs': 3, 'absx': 3, 'absy': 3}
DECODE = {v[0]: (name, mode, v[1]) for name, modes in OPS.items() for mode, v in modes.items()}


class Asm:
    def __init__(self, org=0xF000, size=4096):
        self.org, self.size, self.items, self.labels = org, size, [], {}

    def label(self, name):
        self.items.append(('label', name))

    def op(self, name, mode='imp', arg=None):
        assert mode in OPS[name], (name, mode)
        self.items.append(('op', name, mode, arg))

    def byte(self, *bs):
        self.items.append(('bytes', list(bs)))

    def build(self, reset_label='start'):
        for pass_ in (0, 1):
            pc, out = self.org, bytearray()
            for it in self.items:
                if it[0] == 'label':
                    self.labels[it[1]] = pc
                elif it[0] == 'bytes':
                    out += bytes(it[1]); pc += len(it[1])
                else:
                    _, name, mode, arg = it
                    opc = OPS[name][mode][0]
                    v = self.labels.get(arg, 0) if isinstance(arg, str) else (arg or 0)
                    if mode == 'rel':
                        d = v - (pc + 2)
                        if pass_ and not -128 <= d <= 127:
                            raise ValueError(f'branch to {arg} out of range')
                        out += bytes([opc, d & 0xFF])
                    elif SIZE[mode] == 2:
                        out += bytes([opc, v & 0xFF])
                    elif SIZE[mode] == 3:
                        out += bytes([opc, v & 0xFF, v >> 8 & 0xFF])
                    else:
                        out += bytes([opc])
                    pc += SIZE[mode]
        assert len(out) <= self.size - 6, 'program too large'
        img = bytearray([0xFF] * self.size)
        img[:len(out)] = out
        r = self.labels[reset_label]
        img[-4:-2] = bytes([r & 0xFF, r >> 8])        # reset vector
        img[-2:] = bytes([r & 0xFF, r >> 8])          # IRQ/BRK
        return bytes(img)


class Emu:
    """6502 subset + TIA colour-clock timing + RIOT timer, for checking."""
    TIA_NAMES = {0x00: 'VSYNC', 0x01: 'VBLANK', 0x02: 'WSYNC', 0x06: 'COLUP0', 0x07: 'COLUP1', 0x08: 'COLUPF',
                 0x09: 'COLUBK', 0x0D: 'PF0', 0x0E: 'PF1', 0x0F: 'PF2', 0x1B: 'GRP0', 0x1C: 'GRP1'}
    # registers that change the picture: a write must land in horizontal blank
    # (colour clock < 68) of a visible line, else the line would be split
    PICTURE = {0x06, 0x07, 0x08, 0x09, 0x0D, 0x0E, 0x0F, 0x1B, 0x1C}

    def __init__(self, img, swcha=0xFF, swchb=0x0B, inpt4=0x80):
        self.rom, self.ram = img, bytearray(128)
        self.a = self.x = self.y = 0; self.sp = 0xFD; self.c = self.z = self.n = 0
        self.pc = img[-4] | img[-3] << 8
        self.cc = 0                     # colour clock within the line (0..227)
        self.line = 0; self.vsync = 0; self.vblank = 0
        self.frames = []                # lines per frame
        self.bad = []                   # picture writes outside hblank on visible lines
        self.timer = 0; self.tdiv = 1; self.tsub = 0
        self.swcha, self.swchb, self.inpt4 = swcha, swchb, inpt4
        self.audv0 = 0
        self.vb_off, self.vb_on = [], []   # lines where VBLANK went off / on

    def tick(self, cpu_cycles):
        for _ in range(cpu_cycles * 3):
            self.cc += 1
            if self.cc == 228:
                self.cc = 0; self.line += 1
        for _ in range(cpu_cycles):
            self.tsub += 1
            if self.tsub >= self.tdiv:
                self.tsub = 0; self.timer = (self.timer - 1) & 0xFF
                if self.timer == 0xFF: self.tdiv = 1

    def rd(self, a):
        a &= 0x1FFF
        if a & 0x1000: return self.rom[a & 0xFFF]
        if a & 0x80 and not a & 0x200: return self.ram[a & 0x7F]
        if a & 0x280 == 0x280:
            r = a & 0x7
            return {0: self.swcha, 2: self.swchb, 4: self.timer}.get(r, 0)
        if (a & 0xF) == 0x0C: return self.inpt4
        return 0

    def wr(self, a, v):
        a &= 0x1FFF
        if a & 0x80 and not a & 0x200 and not a & 0x1000:
            self.ram[a & 0x7F] = v; return
        if a & 0x280 == 0x280:
            if (a & 0x297) in (0x294, 0x295, 0x296, 0x297):
                self.tdiv = {0: 1, 1: 8, 2: 64, 3: 1024}[a & 3]; self.timer = (v - 1) & 0xFF; self.tsub = 0  # a write counts one at once (6532)
            return
        r = a & 0x3F
        if r == 0x02:                   # WSYNC: run to the end of the line
            if self.cc: self.tick_to_line_end()
        elif r == 0x00:
            if v & 2 and not self.vsync:
                self.frames.append(self.line); self.line = 0
            self.vsync = v & 2
        elif r == 0x01:
            if self.vblank and not v & 2: self.vb_off.append(self.line)
            if not self.vblank and v & 2: self.vb_on.append(self.line)
            self.vblank = v & 2
        elif r == 0x19: self.audv0 = v
        if r in self.PICTURE and self.frames and not self.vblank and not self.vsync and self.cc >= 68:
            self.bad.append((len(self.frames), self.line, self.cc, self.TIA_NAMES.get(r, hex(r))))

    def tick_to_line_end(self):
        while self.cc:
            self.tick(1)

    def push(self, v): self.ram[self.sp & 0x7F] = v; self.sp = (self.sp - 1) & 0xFF
    def pull(self): self.sp = (self.sp + 1) & 0xFF; return self.ram[self.sp & 0x7F]
    def nz(self, v): self.z = int(v == 0); self.n = v >> 7; return v

    def step(self):
        opc = self.rom[self.pc & 0xFFF]
        name, mode, cyc = DECODE[opc]
        b1 = self.rom[(self.pc + 1) & 0xFFF]; b2 = self.rom[(self.pc + 2) & 0xFFF]
        self.pc += SIZE[mode]
        ea = {'zp': b1, 'zpx': (b1 + self.x) & 0xFF, 'abs': b1 | b2 << 8, 'absx': ((b1 | b2 << 8) + self.x) & 0xFFFF}.get(mode)
        val = b1 if mode == '#' else (self.rd(ea) if ea is not None and name not in ('sta', 'stx', 'sty', 'jmp', 'jsr') else None)
        extra = 0
        if name in ('sta', 'stx', 'sty'):
            # the register changes at the end of the instruction's last cycle;
            # a WSYNC write then holds the CPU until the next line starts
            self.tick(cyc)
            self.wr(ea, {'sta': self.a, 'stx': self.x, 'sty': self.y}[name])
            return
        if name == 'lda': self.a = self.nz(val)
        elif name == 'ldx': self.x = self.nz(val)
        elif name == 'ldy': self.y = self.nz(val)
        elif name == 'adc': r = self.a + val + self.c; self.c = r >> 8; self.a = self.nz(r & 0xFF)
        elif name == 'sbc': r = self.a - val - (1 - self.c); self.c = int(r >= 0); self.a = self.nz(r & 0xFF)
        elif name == 'and': self.a = self.nz(self.a & val)
        elif name == 'ora': self.a = self.nz(self.a | val)
        elif name == 'eor': self.a = self.nz(self.a ^ val)
        elif name in ('cmp', 'cpx', 'cpy'):
            reg = {'cmp': self.a, 'cpx': self.x, 'cpy': self.y}[name]; r = reg - val
            self.c = int(r >= 0); self.nz(r & 0xFF)
        elif name == 'bit': self.z = int(self.a & val == 0); self.n = val >> 7
        elif name == 'asl': self.c = self.a >> 7; self.a = self.nz(self.a << 1 & 0xFF)
        elif name == 'lsr': self.c = self.a & 1; self.a = self.nz(self.a >> 1)
        elif name == 'inc': self.wr(ea, self.nz((val + 1) & 0xFF))
        elif name == 'dec': self.wr(ea, self.nz((val - 1) & 0xFF))
        elif name == 'inx': self.x = self.nz((self.x + 1) & 0xFF)
        elif name == 'dex': self.x = self.nz((self.x - 1) & 0xFF)
        elif name == 'iny': self.y = self.nz((self.y + 1) & 0xFF)
        elif name == 'dey': self.y = self.nz((self.y - 1) & 0xFF)
        elif name == 'tax': self.x = self.nz(self.a)
        elif name == 'tay': self.y = self.nz(self.a)
        elif name == 'txa': self.a = self.nz(self.x)
        elif name == 'tya': self.a = self.nz(self.y)
        elif name == 'txs': self.sp = self.x
        elif name == 'pha': self.push(self.a)
        elif name == 'pla': self.a = self.nz(self.pull())
        elif name in ('clc', 'sec'): self.c = int(name == 'sec')
        elif name in ('cld', 'sei', 'nop'): pass
        elif name == 'jmp': self.pc = ea
        elif name == 'jsr': r = self.pc - 1; self.push(r >> 8 & 0xFF); self.push(r & 0xFF); self.pc = ea
        elif name == 'rts': lo = self.pull(); hi = self.pull(); self.pc = (lo | hi << 8) + 1
        elif mode == 'rel':
            take = {'bne': not self.z, 'beq': self.z, 'bpl': not self.n, 'bmi': self.n,
                    'bcc': not self.c, 'bcs': self.c}[name]
            if take:
                tgt = (self.pc + (b1 - 256 if b1 > 127 else b1)) & 0xFFFF
                extra = 1 + int((tgt & 0xFF00) != (self.pc & 0xFF00)); self.pc = tgt
        else:
            raise NotImplementedError(name)
        self.tick(cyc + extra)

    def run_frames(self, n):
        while len(self.frames) < n + 1:
            self.step()
        return self.frames[1:n + 1]
