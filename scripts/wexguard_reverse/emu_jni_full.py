import struct,re,subprocess,json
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
    if struct.unpack_from('<I',b,o)[0]!=1: continue
    p_off=struct.unpack_from('<Q',b,o+8)[0]
    p_vaddr=struct.unpack_from('<Q',b,o+16)[0]
    p_filesz=struct.unpack_from('<Q',b,o+32)[0]
    segs.append((p_vaddr,b[p_off:p_off+p_filesz]))

BASE=0x4000000000
CODE_END=0xacb0
mu=Uc(UC_ARCH_ARM64,UC_MODE_LITTLE_ENDIAN)
for va,data in segs:
    page=va & ~0xfff
    offset=va-page
    size=(offset+len(data)+0xfff)&~0xfff
    mu.mem_map(BASE+page, size)
    mu.mem_write(BASE+va,data)
out=subprocess.check_output(['readelf','-r',SO],text=True)
for line in out.splitlines():
    parts=line.split()
    if len(parts)<4: continue
    if 'RELATIV' in line or 'GLOB_DA' in line or 'ABS64' in line:
        mu.mem_write(BASE+int(parts[0],16), struct.pack('<Q',BASE+int(parts[3],16)))

mu.mem_map(BASE+0x10000,0x200000)   # stack
mu.reg_write(UC_ARM64_REG_SP,BASE+0x200000-0x1000)
TLS=BASE+0x310000
mu.mem_map(TLS,0x1000)
mu.mem_write(TLS+40,struct.pack('<Q',0xdeadbeefcafebabe))
mu.reg_write(UC_ARM64_REG_TPIDR_EL0,TLS)

# fake JavaVM: [vm] -> functions ; functions[GetEnv idx 6] at +48
JVM=BASE+0x300000
mu.mem_map(JVM,0x4000)
ENV=JVM+0x800
ENVFUNCS=JVM+0x1000
mu.mem_write(JVM,struct.pack('<Q',JVM+0x400))          # vm->functions
mu.mem_write(JVM+0x400+6*8,struct.pack('<Q',JVM+0x600))# functions[6]=GetEnv
mu.mem_write(ENV,struct.pack('<Q',ENVFUNCS))           # env->functions
# 填满 env func table 全部指向通用的 stub（0x700）
for i in range(256):
    mu.mem_write(ENVFUNCS+i*8,struct.pack('<Q',JVM+0x700))
mu.reg_write(UC_ARM64_REG_X0,JVM)

ext_calls=[]
registrations=[]
def hook_code(mu,address,size,user):
    off=address-BASE
    # 内部辅助函数 0x1530：实参为 null 时给个有效缓冲区，避免空指针崩溃
    if address==BASE+0x1530 and mu.reg_read(UC_ARM64_REG_X0)==0:
        mu.reg_write(UC_ARM64_REG_X0,JVM+0x2000)
        return
    # GetEnv 特例：jint GetEnv(JavaVM* vm, void** penv, jint version) -> 输出走 x1
    if address==JVM+0x600:
        for reg in (UC_ARM64_REG_X1, UC_ARM64_REG_X3):
            try:
                ptr=mu.reg_read(reg)
                if ptr: mu.mem_write(ptr,struct.pack('<Q',ENV))
            except Exception: pass
        mu.reg_write(UC_ARM64_REG_X0,0)
        mu.reg_write(UC_ARM64_REG_PC,mu.reg_read(UC_ARM64_REG_LR))
        return
    # 通用外部调用 stub：识别 RegisterNatives（x3=count 小整数, x2 指向方法数组）
    if off<0 or off>=CODE_END or address==JVM+0x700:
        x0=mu.reg_read(UC_ARM64_REG_X0); x1=mu.reg_read(UC_ARM64_REG_X1)
        x2=mu.reg_read(UC_ARM64_REG_X2); x3=mu.reg_read(UC_ARM64_REG_X3)
        ext_calls.append((hex(address-BASE) if off>=0 else hex(address),hex(x0),hex(x1),hex(x2),hex(x3),hex(mu.reg_read(UC_ARM64_REG_LR))))
        if 0<x3<20 and 0<x2<0x7fffffffff:
            try:
                ents=[]
                for i in range(x3):
                    e=x2+i*24
                    np_=struct.unpack('<Q',bytes(mu.mem_read(e,8)))[0]
                    sp_=struct.unpack('<Q',bytes(mu.mem_read(e+8,8)))[0]
                    fp_=struct.unpack('<Q',bytes(mu.mem_read(e+16,8)))[0]
                    name=bytes(mu.mem_read(np_,64)).split(b'\0')[0].decode('utf-8','ignore')
                    sig=bytes(mu.mem_read(sp_,96)).split(b'\0')[0].decode('utf-8','ignore')
                    if name and name.isprintable() and sig.startswith('('):
                        ents.append({'name':name,'sig':sig,'fn':hex(fp_-BASE) if fp_>=BASE else hex(fp_)})
                if ents: registrations.append(ents)
            except Exception: pass
        mu.reg_write(UC_ARM64_REG_X0,0)
        mu.reg_write(UC_ARM64_REG_PC,mu.reg_read(UC_ARM64_REG_LR))
mu.hook_add(UC_HOOK_CODE,hook_code)

try:
    mu.emu_start(BASE+0xea0,BASE+0x1000,timeout=20_000_000)
    print('JNI_OnLoad OK')
except UcError as e:
    print('emu err',e,'PC=',hex(mu.reg_read(UC_ARM64_REG_PC)))
    n=mu.reg_read(UC_ARM64_REG_PC)
    print('当前指令:', re.sub(r'\s+',' ',subprocess.check_output(['aarch64-linux-gnu-objdump','-d','--start-address=0x%x'%(n-BASE),'--stop-address=0x%x'%(n-BASE+4),SO],text=True).strip().splitlines()[-1]))
    for r,name in [(UC_ARM64_REG_X0,'x0'),(UC_ARM64_REG_X1,'x1'),(UC_ARM64_REG_X2,'x2'),(UC_ARM64_REG_X8,'x8'),(UC_ARM64_REG_LR,'lr'),(UC_ARM64_REG_SP,'sp')]:
        print(f'  {name}=0x{mu.reg_read(r):x}')
print('\nRegisterNatives 捕获:',len(registrations),'组')
print('外部调用',len(ext_calls),'次:')
for c in ext_calls[:40]: print('  pc=%s x0=%s x1=%s x2=%s x3=%s lr=%s'%c)
for grp in registrations:
    for m in grp: print(f"  {m['name']:24s} {m['sig']:45s} fn@{m['fn']}")
json.dump(registrations,open('/tmp/tvsrc/native_methods.json','w'),indent=2)

# dump 完整解码后的 .data 区，并打印 FindClass 参数指向的字符串
data=bytes(mu.mem_read(BASE+0xc000,0xa00))
open('/tmp/tvsrc/wexguard_v8_data_jni.bin','wb').write(data)
strs=[s.decode('ascii','ignore') for s in re.findall(rb'[\x20-\x7e]{4,}',data)]
print('\n解码后字符串:',len(strs))
for s in strs: print('  ',s[:120])
for addr in (0xc4a0,0xc480,0xc4c0):
    try:
        raw=bytes(mu.mem_read(BASE+addr,64))
        print(f'{hex(addr)}: {raw.split(bytes([0]))[0]}')
    except Exception as e:
        print(f'{hex(addr)} fail {e}')
