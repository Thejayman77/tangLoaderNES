#!/usr/bin/env python3
# Save-state test ROMs for the mappers without a game in the sim set:
# MMC5 (5), CPROM (13), BxROM (34), FME-7 (69), NES-Event (105).
#   python3 jsj/sim_ss/testroms/mkroms.py OUTDIR
# Each one switches banks every frame (and mid-frame by IRQ where the board
# has one), writes its RAMs, moves sprites, scrolls and plays notes, so a
# mapper register missing from the state chain changes the pictures after a
# load (jsj/sim_ss/sstest.sh compares every frame and the sound).
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asm6502 import assemble

ZP = dict(FR=0x10, CNT=0x11, T0=0x12, T1=0x13, SCY=0x16, CTRL=0x17)

COMMON = '''
reset:
 sei
 cld
 ldx #$FF
 txs
 lda #0
 sta $2000
 sta $2001
 sta $4010
 lda #$40
 sta $4017
 bit $2002
vw1:
 bit $2002
 bpl vw1
 lda #0
 tax
clr:
 sta $00,x
 sta $0300,x
 inx
 bne clr
vw2:
 bit $2002
 bpl vw2
 lda #$80
 sta CTRL
{init}
 lda #$3F
 sta $2006
 lda #0
 sta $2006
 ldx #0
pal:
 lda paltab,x
 sta $2007
 inx
 cpx #32
 bne pal
 lda #$20
 sta $2006
 lda #0
 sta $2006
 sta T0
 ldy #0
ntp:
 ldx #0
ntb:
 txa
 clc
 adc T0
 sta $2007
 inx
 bne ntb
 lda T0
 clc
 adc #$1D
 sta T0
 iny
 cpy #16
 bne ntp
 ldx #0
sp:
 txa
 sta $0200,x
 inx
 bne sp
 lda #$0F
 sta $4015
 bit $2002
 lda CTRL
 sta $2000
 lda #$1E
 sta $2001
 cli
main:
 inc CNT
{main}
 jmp main

nmi:
 pha
 txa
 pha
 tya
 pha
 lda #0
 sta $2003
 lda #2
 sta $4014
 inc FR
 inc $0203
 inc $0207
 dec $020B
{nmi}
 lda FR
 and #15
 bne nosnd
 lda #$BF
 sta $4000
 lda FR
 sta $4002
 lda #$09
 sta $4003
 lda #$81
 sta $4008
 lda FR
 eor #$55
 sta $400A
 lda #$0A
 sta $400B
nosnd:
 bit $2002
 lda FR
 sta $2005
 lda SCY
 sta $2005
 lda CTRL
 sta $2000
 pla
 tay
 pla
 tax
 pla
 rti

irq:
 pha
 txa
 pha
 tya
 pha
{irq}
 pla
 tay
 pla
 tax
 pla
 rti

paltab:
 .byte $0F,$01,$11,$21, $0F,$06,$16,$26, $0F,$09,$19,$29, $0F,$04,$14,$24
 .byte $0F,$02,$12,$22, $0F,$07,$17,$27, $0F,$0A,$1A,$2A, $0F,$05,$15,$25
banktab:
 .byte 0,1,2,3,4,5,6,7
'''

# chr RAM fill: 8 KB at $0000 (pattern ^ T1)
CHR_RAM_FILL = '''
 lda #0
 sta $2006
 sta $2006
 ldy #0
crp:
 ldx #0
crb:
 txa
 eor T1
 sta $2007
 inx
 bne crb
 lda T1
 clc
 adc #$35
 sta T1
 iny
 cpy #{pages}
 bne crp
'''


def code(init='', nmi='', irq='', main=''):
    src = COMMON.format(init=init, nmi=nmi, irq=irq, main=main)
    b, syms = assemble(src, 0xE000, ZP)
    assert len(b) <= 0x1FFA, len(b)
    bank = bytearray(b) + bytes(0x2000 - len(b))
    for off, name in ((0x1FFA, 'nmi'), (0x1FFC, 'reset'), (0x1FFE, 'irq')):
        bank[off] = syms[name] & 0xFF
        bank[off + 1] = syms[name] >> 8
    return bytes(bank)


def chr_rom(kb):
    out = bytearray()
    for b in range(kb):
        for t in range(64):
            out += bytes(((b * 37) ^ (t * 5) ^ (r * 0x11)) & 0xFF for r in range(8))
            out += bytes((b * 13 + t + r * 3) & 0xFF for r in range(8))
    return bytes(out)


def ines(mapper, prg, chr_, flags6_low=0):
    h = bytearray(b'NES\x1a')
    h += bytes([len(prg) // 16384, len(chr_) // 8192, (mapper & 0xF) << 4 | flags6_low, mapper & 0xF0])
    h += bytes(8)
    return bytes(h) + prg + chr_


def prg_8k(nbanks, codebank):
    """nbanks 8 KB banks: bank k filled with k, the last one is the code."""
    return b''.join(bytes([k]) * 0x2000 for k in range(nbanks - 1)) + codebank


def prg_upper(n16, codebank):
    """16 KB banks whose upper 8 KB are all the code (any mapping runs it); lower 8 KB = bank id"""
    return b''.join(bytes([k]) * 0x2000 + codebank for k in range(n16))


def mmc5():
    init = '''
 lda #3
 sta $5100
 sta $5101
 lda #2
 sta $5102
 lda #1
 sta $5103
 lda #0
 sta $5104
 lda #$78
 sta $5105
 lda #$33
 sta $5106
 lda #2
 sta $5107
 lda #0
 sta $5113
 lda #$81
 sta $5114
 lda #$82
 sta $5115
 lda #$83
 sta $5116
 lda #$FF
 sta $5117
 ldx #0
ci:
 txa
 sta $5120,x
 inx
 cpx #12
 bne ci
 lda #0
 sta $5130
 lda #100
 sta $5203
 lda #$80
 sta $5204
 lda #$BF
 sta $5000
 lda #$40
 sta $5002
 lda #$08
 sta $5003
 lda #$03
 sta $5015
'''
    nmi = '''
 ldx #0
 lda FR
cb:
 sta $5120,x
 clc
 adc #3
 inx
 cpx #12
 bne cb
 lda FR
 lsr a
 lsr a
 and #15
 ora #$80
 sta $5114
 lda $8000
 sta SCY
 lda FR
 sta $5205
 lda #3
 sta $5206
 lda $5205
 sta $0200
 lda $6010
 sta $0204
 lda FR
 asl a
 lda #0
 rol a
 sta $5104
 lda FR
 and #$40
 beq nosplit
 lda #$88
 sta $5200
 lda FR
 sta $5201
 lsr a
 lsr a
 sta $5202
 jmp sdone
nosplit:
 lda #0
 sta $5200
sdone:
 lda FR
 and #$20
 ora #$80
 sta CTRL
 lda FR
 and #63
 clc
 adc #60
 sta $5203
 lda FR
 and #$80
 beq mA
 lda #$E4
 jmp mB
mA:
 lda #$78
mB:
 sta $5105
'''
    irq = '''
 lda $5204
 ldx #0
 lda FR
 eor #$5A
c2:
 sta $5120,x
 clc
 adc #5
 inx
 cpx #8
 bne c2
 lda FR
 and #7
 ora #$80
 sta $5115
'''
    main = '''
 ldx CNT
 lda FR
 sta $5C00,x
 sta $6000,x
 and #7
 sta $5113
'''
    c = code(init, nmi, irq, main)
    return ines(5, prg_8k(16, c), chr_rom(128), 0x02)


def fme7():
    init = '''
 lda #8
 sta $8000
 lda #$C0
 sta $A000
 ldx #9
pi:
 stx $8000
 txa
 sec
 sbc #8
 sta $A000
 inx
 cpx #12
 bne pi
 ldx #0
ci:
 stx $8000
 stx $A000
 inx
 cpx #8
 bne ci
 lda #$C
 sta $8000
 lda #0
 sta $A000
 lda #$D
 sta $8000
 lda #0
 sta $A000
'''
    nmi = '''
 ldx #0
cb:
 stx $8000
 txa
 asl a
 clc
 adc FR
 sta $A000
 inx
 cpx #8
 bne cb
 lda #9
 sta $8000
 lda FR
 lsr a
 lsr a
 and #15
 sta $A000
 lda $8000
 sta SCY
 lda #$C
 sta $8000
 lda FR
 lsr a
 lsr a
 lsr a
 lsr a
 lsr a
 lsr a
 sta $A000
 lda $6005
 sta $0208
 lda #$E
 sta $8000
 lda #$88
 sta $A000
 lda #$F
 sta $8000
 lda #$2C
 sta $A000
 lda #$D
 sta $8000
 lda #$81
 sta $A000
'''
    irq = '''
 lda #$D
 sta $8000
 lda #0
 sta $A000
 ldx #0
c2:
 stx $8000
 txa
 clc
 adc FR
 eor #$33
 sta $A000
 inx
 cpx #4
 bne c2
'''
    main = '''
 ldx CNT
 lda FR
 sta $6000,x
 lda #8
 sta $8000
 lda #$C0
 sta $A000
'''
    c = code(init, nmi, irq, main)
    return ines(69, prg_8k(16, c), chr_rom(128), 0x02)


def bnrom():
    init = CHR_RAM_FILL.format(pages=32)
    nmi = '''
 lda FR
 lsr a
 lsr a
 lsr a
 and #3
 tax
 txa
 sta banktab,x
 lda $8000
 sta SCY
 lda #$00
 sta $2006
 lda FR
 sta $2006
 sta $2007
'''
    c = code(init, nmi)
    # 4 x 32 KB: 24 KB of the bank id, then the code
    prg = b''.join(bytes([k]) * 0x6000 + c for k in range(4))
    return ines(34, prg, b'', 0x01)


def cprom():
    init = '''
 lda #0
 sta T1
 sta banktab
''' + CHR_RAM_FILL.format(pages=16).replace('crp', 'crp0').replace('crb', 'crb0') + '''
 ldx #0
cbk:
 txa
 sta banktab,x
 stx T0
 lda #$10
 sta $2006
 lda #0
 sta $2006
 txa
 asl a
 asl a
 asl a
 asl a
 asl a
 asl a
 sta T1
 ldy #0
crp1:
 ldx #0
crb1:
 txa
 eor T1
 sta $2007
 inx
 bne crb1
 inc T1
 iny
 cpy #16
 bne crp1
 ldx T0
 inx
 cpx #4
 bne cbk
 lda #$90
 sta CTRL
'''
    nmi = '''
 lda FR
 lsr a
 lsr a
 and #3
 tax
 txa
 sta banktab,x
 lda FR
 and #$0F
 ora #$10
 sta $2006
 lda FR
 sta $2006
 sta $2007
'''
    c = code(init, nmi)
    prg = bytes([0xA5]) * 0x6000 + c
    return ines(13, prg, b'', 0x01)


def nwc():
    # MMC1 serial writes: A = value, 5 writes
    def w(addr):
        return '\n'.join([' sta $%04X\n lsr a' % addr] * 4 + [' sta $%04X' % addr])
    init = '''
 lda #$80
 sta $8000
 lda #$0E
''' + w(0x8000) + '''
 lda #$00
''' + w(0xA000) + '''
 lda #$10
''' + w(0xA000) + '''
 lda #$00
''' + w(0xA000) + CHR_RAM_FILL.format(pages=32)
    nmi = '''
 lda FR
 lsr a
 lsr a
 and #$0E
 sta T0
 lda FR
 lsr a
 lsr a
 and #$08
 ora T0
''' + w(0xA000) + '''
 lda FR
 lsr a
 lsr a
 and #7
''' + w(0xE000) + '''
 lda $8000
 sta SCY
 lda #0
 sta $2006
 lda FR
 sta $2006
 sta $2007
'''
    main = '''
 ldx CNT
 lda FR
 sta $6000,x
'''
    c = code(init, nmi, '', main)
    return ines(105, prg_upper(16, c), b'', 0x02)


if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else '.'
    os.makedirs(out, exist_ok=True)
    for name, f in (('t_mmc5', mmc5), ('t_fme7', fme7), ('t_bnrom', bnrom), ('t_cprom', cprom), ('t_nwc', nwc)):
        data = f()
        open(os.path.join(out, name + '.nes'), 'wb').write(data)
        print(name, len(data), 'bytes, mapper', (data[6] >> 4) | (data[7] & 0xF0))
