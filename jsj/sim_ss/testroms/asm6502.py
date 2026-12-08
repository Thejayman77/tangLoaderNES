# Minimal two-pass 6502 assembler for the save-state test ROMs (no cc65 needed).
# Lines: "label:", "mnemonic operand", ".byte a,b", ".word x", "; comment".
# Operands: #expr, expr, expr,x, expr,y, (expr),y, a / none.
# expr: $hex, %bin, decimal, label, label+n, label-n, <expr, >expr.
import re

OPS = {
    'lda': dict(imm=0xA9, zp=0xA5, zpx=0xB5, abs=0xAD, absx=0xBD, absy=0xB9, indy=0xB1),
    'ldx': dict(imm=0xA2, zp=0xA6, abs=0xAE, absy=0xBE),
    'ldy': dict(imm=0xA0, zp=0xA4, abs=0xAC, absx=0xBC),
    'sta': dict(zp=0x85, zpx=0x95, abs=0x8D, absx=0x9D, absy=0x99, indy=0x91),
    'stx': dict(zp=0x86, abs=0x8E),
    'sty': dict(zp=0x84, abs=0x8C),
    'adc': dict(imm=0x69, zp=0x65, abs=0x6D, absx=0x7D),
    'sbc': dict(imm=0xE9, zp=0xE5, abs=0xED),
    'and': dict(imm=0x29, zp=0x25, abs=0x2D, absx=0x3D),
    'ora': dict(imm=0x09, zp=0x05, abs=0x0D, absx=0x1D),
    'eor': dict(imm=0x49, zp=0x45, abs=0x4D),
    'cmp': dict(imm=0xC9, zp=0xC5, abs=0xCD, absx=0xDD),
    'cpx': dict(imm=0xE0, zp=0xE4),
    'cpy': dict(imm=0xC0, zp=0xC4),
    'inc': dict(zp=0xE6, zpx=0xF6, abs=0xEE, absx=0xFE),
    'dec': dict(zp=0xC6, abs=0xCE),
    'bit': dict(zp=0x24, abs=0x2C),
    'asl': dict(acc=0x0A, zp=0x06), 'lsr': dict(acc=0x4A, zp=0x46),
    'rol': dict(acc=0x2A, zp=0x26), 'ror': dict(acc=0x6A, zp=0x66),
    'jmp': dict(abs=0x4C), 'jsr': dict(abs=0x20),
}
BR = dict(bpl=0x10, bmi=0x30, bvc=0x50, bvs=0x70, bcc=0x90, bcs=0xB0, bne=0xD0, beq=0xF0)
IMP = dict(rts=0x60, rti=0x40, sei=0x78, cli=0x58, cld=0xD8, clc=0x18, sec=0x38, tax=0xAA, txa=0x8A,
           tay=0xA8, tya=0x98, txs=0x9A, tsx=0xBA, inx=0xE8, iny=0xC8, dex=0xCA, dey=0x88, pha=0x48,
           pla=0x68, php=0x08, plp=0x28, nop=0xEA)
SIZE = dict(imm=2, zp=2, zpx=2, indy=2, abs=3, absx=3, absy=3, acc=1, imp=1, rel=2)


def assemble(src, org, syms=None):
    """Returns bytes assembled at org. syms: predefined constants."""
    syms = dict(syms or {})
    lines = []
    for raw in src.split('\n'):
        ln = raw.split(';')[0].strip()
        while True:
            m = re.match(r'^([A-Za-z_][\w]*):\s*(.*)$', ln)
            if not m: break
            lines.append(('label', m.group(1))); ln = m.group(2).strip()
        m = re.match(r'^([A-Za-z_]\w*)\s*=\s*(.+)$', ln)
        if m: lines.append(('equ', m.group(1), m.group(2))); continue
        if ln: lines.append(('ins', ln))

    def atom(t, final):
        t = t.strip()
        if t.startswith('$'): return int(t[1:], 16)
        if t.startswith('%'): return int(t[1:], 2)
        if t.isdigit(): return int(t)
        if t in syms: return syms[t]
        if final: raise ValueError('unknown symbol ' + t)
        return 0x1234

    def ev(e, final):
        e = e.strip()
        if e.startswith('<'): return ev(e[1:], final) & 0xFF
        if e.startswith('>'): return (ev(e[1:], final) >> 8) & 0xFF
        v = 0
        for t in re.findall(r'[+-]?[^+-]+', e):
            sg = -1 if t.startswith('-') else 1
            v += sg * atom(t.lstrip('+-'), final)
        return v

    def known_small(e):
        e = e.strip()
        if e.startswith('<') or e.startswith('>'): return True
        for t in re.findall(r'[+-]?[^+-]+', e):
            t = t.lstrip('+-').strip()
            if re.match(r'^[A-Za-z_]', t) and t not in consts: return False
        try:
            return ev(e, True) < 0x100
        except ValueError:
            return False

    consts = set()
    for p in (0, 1):
        pc, out = org, bytearray()
        for it in lines:
            if it[0] == 'label':
                if p == 0: syms[it[1]] = pc
                continue
            if it[0] == 'equ':
                syms[it[1]] = ev(it[2], p == 1); consts.add(it[1]); continue
            ln = it[1]
            mn, _, op = ln.partition(' ')
            mn, op = mn.lower(), op.strip()
            if mn == '.byte':
                for x in op.split(','): out.append(ev(x, p == 1) & 0xFF)
                pc = org + len(out); continue
            if mn == '.word':
                for x in op.split(','):
                    v = ev(x, p == 1); out += bytes([v & 0xFF, v >> 8 & 0xFF])
                pc = org + len(out); continue
            if mn in IMP and op in ('',):
                out.append(IMP[mn])
            elif mn in BR:
                t = ev(op, p == 1); d = t - (pc + 2)
                if p == 1 and not -128 <= d <= 127: raise ValueError('branch out of range: ' + ln)
                out += bytes([BR[mn], d & 0xFF])
            else:
                modes = OPS[mn]
                if op == '' or op.lower() == 'a':
                    out.append(modes['acc'])
                elif op.startswith('#'):
                    out += bytes([modes['imm'], ev(op[1:], p == 1) & 0xFF])
                else:
                    m = re.match(r'^\((.+)\),\s*y$', op, re.I)
                    if m:
                        out += bytes([modes['indy'], ev(m.group(1), p == 1) & 0xFF])
                    else:
                        idx = None
                        m = re.match(r'^(.+),\s*([xy])$', op, re.I)
                        if m: op, idx = m.group(1), m.group(2).lower()
                        v = ev(op, p == 1)
                        small = known_small(op)
                        mode = ('zp' if small else 'abs') + (idx or '')
                        if mode not in modes: mode = 'abs' + (idx or '')
                        if mode not in modes: raise ValueError('bad mode: ' + ln)
                        out.append(modes[mode])
                        out += bytes([v & 0xFF]) if mode.startswith('zp') else bytes([v & 0xFF, v >> 8 & 0xFF])
            pc = org + len(out)
    return bytes(out), syms
