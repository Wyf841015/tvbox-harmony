import struct
from unicorn import *
from unicorn.arm64_const import *

SO='/tmp/tvsrc/wexguard_v8.so'
b=open(SO,'rb').read()
e_phoff=struct.unpack_from('<Q',b,0x20)[0]
e_phentsize=struct.unpack_from('<H',b,0x36)[0]
e_phnum=struct.unpack_from('<H',b,0x38)[0]
segs=[]
for i in range(e_phnum):
    o=e_phoff+i*e_phentsize
    p_type=struct.unpack_from('<I',b,o)[0]
    if p_type!=1: continue
    p_off=struct.unpack_from('<Q',b,o+8)[0]
    p_vaddr=struct.unpack_from('<Q',b,o+16)[0]
    p_filesz=struct.unpack_from('<Q',b,o+32)[0]
    segs.append((p_vaddr,b[p_off:p_off+p_filesz]))
    print(f'LOAD vaddr=0x{p_vaddr:x} off=0x{p_off:x} size={p_filesz}')

BASE=0x4000000000
mu=Uc(UC_ARCH_ARM64,UC_MODE_LITTLE_ENDIAN)
for va,data in segs:
    page=va & ~0xfff
    offset=va-page
    size=(offset+len(data)+0xfff)&~0xfff
    mu.mem_map(BASE+page, size)
    mu.mem_write(BASE+va,data)
mu.mem_map(BASE+0x10000,0x200000)
STACK=BASE+0x200000-0x1000
mu.reg_write(UC_ARM64_REG_SP,STACK)
RET=BASE+0x1000
mu.mem_write(RET,b'\x00\x00\x00\x00')
try:
    mu.emu_start(BASE+0x1a44, RET, timeout=10_000_000)
    print('decode 执行完成')
except UcError as e:
    print('emu err',e, 'PC=',hex(mu.reg_read(UC_ARM64_REG_PC)))
data=bytes(mu.mem_read(BASE+0xc000,0x400))
open('/tmp/tvsrc/wexguard_v8_data_decoded.bin','wb').write(data)
print('decoded .data 前 256B:')
print(data[:256].hex(' '))
