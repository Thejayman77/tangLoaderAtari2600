#!/usr/bin/env python3
"""Save-state chain segments for the upstream VHDL (docs/STATES.md).

Prints the VHDL for one chain segment: the registers of one clocked process,
shifted one place per clock while ss_en is high. Paste the output into the
process (the variable declaration, the shift block in the ss_en branch, the
tap as a concurrent statement after the process).

    python3 tools/ss_seg.py IN OUT name:kind[:width] ...

  IN, OUT   the segment's input bit and its output (tap) signal
  kinds     sl (std_logic), v:W (std_logic_vector), u:W (unsigned),
            e:W:TYPE (enumeration, W bits), var:v:W / var:u:W (a process
            variable: assigned with :=; it may not be the last register)

The chain shifts towards the last register: IN goes into the first
register's top bit, the last register's bit 0 is OUT."""
import sys

def main(a):
    sin, sout, regs = a[0], a[1], []
    for s in a[2:]:
        p = s.split(':')
        var = p[0] == 'var'
        if var: p = p[1:]
        name, kind = p[0], p[1]
        if kind == 'sl': w, typ = 1, None
        elif kind in ('v', 'u'): w, typ = int(p[2]), None
        elif kind == 'e': w, typ = int(p[2]), p[3]
        else: raise SystemExit('bad kind ' + s)
        regs.append((name, kind, w, typ, var))
    assert not regs[-1][4] and regs[-1][1] != 'e', 'the last register must be a signal and not an enumeration (it is the tap)'
    n = sum(r[2] for r in regs)
    def tov(r):
        name, kind, w, typ, _ = r
        if kind in ('sl', 'v'): return name
        if kind == 'u': return f'std_logic_vector({name})'
        return f'std_logic_vector(to_unsigned({typ}\'pos({name}), {w}))'
    print(f'-- {n} bits')
    print(f'variable ssv: std_logic_vector({n} downto 0);')
    print(f'ssv := {sin} & ' + ' & '.join(tov(r) for r in regs) + ';')
    top = n  # register i takes ssv(top downto top-w+1): the new value is ssv(n downto 1)
    for name, kind, w, typ, var in regs:
        op = ':=' if var else '<='
        sl = f'ssv({top})' if kind == 'sl' else f'ssv({top} downto {top - w + 1})'
        if kind == 'u': sl = f'unsigned({sl})'
        if kind == 'e': sl = f"{typ}'val(to_integer(unsigned({sl})))"
        print(f'{name} {op} {sl};')
        top -= w
    name, kind, w, typ, _ = regs[-1]
    tap = name if kind == 'sl' else f'{name}(0)'
    print(f'{sout} <= {tap};')

if __name__ == '__main__':
    main(sys.argv[1:])
