import struct,subprocess,re
from unicorn import *
from unicorn.arm64_const import *

SO='/tmp/tvsrc/wexguard_v8.so'
b=open(SO,'rb').read()
e_phoff=struct.unpack_from('<Q',b,0x20)[0]; e_phentsize=struct.unpack_from('<H',b,0x36)[0]; e_phnum=struct.unpack_from('<H',b,0x38)[0]
segs=[]
for i in range(e_phnum):
    o=e_phoff+i*e_phentsize
    if struct.unpack_from('<I',b,o)[0]!=1: continue
    segs.append((struct.unpack_from('<Q',b,o+16)[0], b[struct.unpack_from('<Q',b,o+8)[0]:][:struct.unpack_from('<Q',b,o+32)[0]]))
BASE=0x4000000000
mu=Uc(UC_ARCH_ARM64,UC_MODE_LITTLE_ENDIAN)
for va,data in segs:
    page=va & ~0xfff
    mu.mem_map(BASE+page, ((va-page)+len(data)+0xfff)&~0xfff)
    mu.mem_write(BASE+va,data)
for line in subprocess.check_output(['readelf','-r',SO],text=True).splitlines():
    p=line.split()
    if len(p)>=4 and ('RELATIV' in line or 'GLOB_DA' in line or 'ABS64' in line):
        mu.mem_write(BASE+int(p[0],16), struct.pack('<Q',BASE+int(p[3],16)))
mu.mem_map(BASE+0x10000,0x40000)
mu.reg_write(UC_ARM64_REG_SP,BASE+0x40000-0x1000)
mu.mem_map(BASE+0x310000,0x1000)
mu.mem_write(BASE+0x310000+40,struct.pack('<Q',0xdeadbeefcafebabe))
mu.reg_write(UC_ARM64_REG_TPIDR_EL0,BASE+0x310000)
mu.reg_write(UC_ARM64_REG_LR,BASE+0x1000)
try: mu.emu_start(BASE+0x1a44,BASE+0x1000,timeout=20_000_000)
except UcError: pass

blob=bytes(mu.mem_read(BASE+0xbce0,0x1000))   # .data 段(sz~0x8c7)+余量
open('/tmp/tvsrc/wexguard_data_plain.bin','wb').write(blob)

def cstr(off):
    try:
        raw=bytes(mu.mem_read(BASE+off,96))
        return raw.split(bytes([0]))[0]
    except Exception: return b''

print('=== .data 解密后字符串表（按地址）===')
off=0
while off<len(blob):
    raw=blob[off:off+120]
    s=raw.split(bytes([0]))[0]
    if len(s)>=3:
        try: txt=s.decode('utf-8')
        except Exception: txt=None
        if txt is None:
            try: txt='<xor50>'+bytes(c^0x50 for c in s).decode('utf-8')
            except Exception: txt='<bin>'+s.hex()
        print(f'  0x{0xbce0+off:04x}: {txt}')
        off+=len(s)+1
    else:
        off+=1
print('\n=== getSpider 引用的关键地址 ===')
for a in (0xc060,0xc080,0xc090,0xc0c0,0xc130,0xc14c,0xc0a0):
    raw=cstr(a)
    try: t=raw.decode('utf-8')
    except Exception:
        try: t='<xor50>'+bytes(c^0x50 for c in raw).decode('utf-8')
        except Exception: t='<bin>'+raw.hex()
    print(f'  0x{a:04x}: {t}')
