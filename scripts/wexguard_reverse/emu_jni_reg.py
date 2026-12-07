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
    segs.append((struct.unpack_from('<Q',b,o+16)[0], b[struct.unpack_from('<Q',b,o+8)[0]:][:struct.unpack_from('<Q',b,o+32)[0]]))

BASE=0x4000000000
CODE_END=0xacb0
mu=Uc(UC_ARCH_ARM64,UC_MODE_LITTLE_ENDIAN)
for va,data in segs:
    page=va & ~0xfff
    mu.mem_map(BASE+page, ((va-page)+len(data)+0xfff)&~0xfff)
    mu.mem_write(BASE+va,data)
for line in subprocess.check_output(['readelf','-r',SO],text=True).splitlines():
    p=line.split()
    if len(p)>=4 and ('RELATIV' in line or 'GLOB_DA' in line or 'ABS64' in line):
        mu.mem_write(BASE+int(p[0],16), struct.pack('<Q',BASE+int(p[3],16)))

mu.mem_map(BASE+0x10000,0x200000)
mu.reg_write(UC_ARM64_REG_SP,BASE+0x200000-0x1000)
mu.mem_map(BASE+0x310000,0x1000)
mu.mem_write(BASE+0x310000+40,struct.pack('<Q',0xdeadbeefcafebabe))
mu.reg_write(UC_ARM64_REG_TPIDR_EL0,BASE+0x310000)

# ---- fake JavaVM / JNIEnv ----
JVM=BASE+0x300000
mu.mem_map(JVM,0x8000)
ENV=JVM+0x800
ENVF=JVM+0x1000           # env function table
mu.mem_write(JVM,struct.pack('<Q',JVM+0x400))
mu.mem_write(JVM+0x400+6*8,struct.pack('<Q',JVM+0x600))   # GetEnv => stub
mu.mem_write(ENV,struct.pack('<Q',ENVF))

STUB_GETENV = JVM+0x600
STUB_GENERIC = JVM+0x700
# JNINativeInterface 索引
IDX_FINDCLASS=6; IDX_GETMETHODID=33; IDX_GETSTATICMETHODID=113
IDX_GETSTATICFIELDID=144; IDX_NEWSTRINGUTF=167; IDX_GETSTRINGUTFCHARS=169
IDX_REGISTERNATIVES=215
for i in range(256):
    mu.mem_write(ENVF+i*8,struct.pack('<Q',STUB_GENERIC))
mu.mem_write(ENVF+IDX_REGISTERNATIVES*8,struct.pack('<Q',JVM+0xA00))   # 捕获点
JCLASS=JVM+0x2000
JMETHOD=JVM+0x2100
JSTRING=JVM+0x2200
STRBUF=JVM+0x3000
mu.mem_write(JCLASS,b'fakeclass\0')
mu.mem_write(JMETHOD,b'fakemethod\0')
mu.mem_write(JSTRING,b'fakejstring\0')
mu.mem_write(STRBUF,b'https://fake.host/path\0')

found=[]
ext=[]
def hook_code(mu,address,size,user):
    off=address-BASE
    if address==STUB_GETENV:      # GetEnv(vm, void** penv, ver) -> 输出 x1
        for r in (UC_ARM64_REG_X1,UC_ARM64_REG_X3):
            try:
                p=mu.reg_read(r)
                if p: mu.mem_write(p,struct.pack('<Q',ENV))
            except Exception: pass
        mu.reg_write(UC_ARM64_REG_X0,0); mu.reg_write(UC_ARM64_REG_PC,mu.reg_read(UC_ARM64_REG_LR)); return
    if address==BASE+0x1530 and mu.reg_read(UC_ARM64_REG_X0)==0:
        mu.reg_write(UC_ARM64_REG_X0,JVM+0x4000); return
    if address==JVM+0xA00:        # RegisterNatives(env, clazz, methods, n)
        cnt=mu.reg_read(UC_ARM64_REG_X3); arr=mu.reg_read(UC_ARM64_REG_X2)
        try:
            for i in range(cnt if 0<cnt<32 else 0):
                e=arr+i*24
                np_=struct.unpack('<Q',bytes(mu.mem_read(e,8)))[0]
                sp_=struct.unpack('<Q',bytes(mu.mem_read(e+8,8)))[0]
                fp_=struct.unpack('<Q',bytes(mu.mem_read(e+16,8)))[0]
                name=bytes(mu.mem_read(np_,64)).split(bytes([0]))[0].decode('utf-8','ignore')
                sig=bytes(mu.mem_read(sp_,96)).split(bytes([0]))[0].decode('utf-8','ignore')
                found.append({'name':name,'sig':sig,'fn':hex(fp_-BASE) if fp_>=BASE else hex(fp_)})
        except Exception as ex:
            found.append({'err':str(ex)})
        mu.reg_write(UC_ARM64_REG_X0,0); mu.reg_write(UC_ARM64_REG_PC,mu.reg_read(UC_ARM64_REG_LR)); return
    if off<0 or off>=CODE_END or address==STUB_GENERIC:
        # 按调用来源的 slot 判断返回什么
        lr=mu.reg_read(UC_ARM64_REG_LR)
        ret=0
        if address==STUB_GENERIC:
            # 反查是哪个 slot 被调用：搜索 ENVF 里等于 STUB_GENERIC 是全部，无法区分 -> 用 x0/x1 特征兜底
            ret=JCLASS if mu.reg_read(UC_ARM64_REG_X0)==ENV else 0
        ext.append((hex(address-BASE) if off>=0 else 'ext',hex(mu.reg_read(UC_ARM64_REG_X0)),
                    hex(mu.reg_read(UC_ARM64_REG_X1)),hex(mu.reg_read(UC_ARM64_REG_X2)),
                    hex(mu.reg_read(UC_ARM64_REG_X3)),hex(lr)))
        mu.reg_write(UC_ARM64_REG_X0,ret)
        mu.reg_write(UC_ARM64_REG_PC,lr)
mu.hook_add(UC_HOOK_CODE,hook_code)
mu.reg_write(UC_ARM64_REG_X0,JVM)

# 先执行 .datadiv_decode(0x1a44) 解密 .data 字符串（JNI_OnLoad 依赖它）
mu.reg_write(UC_ARM64_REG_LR,BASE+0x1000)
try:
    mu.emu_start(BASE+0x1a44,BASE+0x1000,timeout=20_000_000)
    print('.datadiv_decode 完成')
except UcError as e:
    print('.datadiv_decode 停止:',e)
# 重置寄存器再跑 JNI_OnLoad
mu.reg_write(UC_ARM64_REG_SP,BASE+0x200000-0x1000)
mu.reg_write(UC_ARM64_REG_LR,BASE+0x1000)
mu.reg_write(UC_ARM64_REG_X0,JVM)

try:
    mu.emu_start(BASE+0xea0,BASE+0x1000,timeout=30_000_000)
    print('JNI_OnLoad 完整跑通')
except UcError as e:
    print('emu err',e,'PC=',hex(mu.reg_read(UC_ARM64_REG_PC)),
          'lr=',hex(mu.reg_read(UC_ARM64_REG_LR)))
print('\n=== RegisterNatives 捕获 ===')
for m in found: print(' ',m)
print(f'\n外部/桩调用 {len(ext)} 次')
for e in ext[:25]: print('  ',e)
if found:
    json.dump(found,open('/tmp/tvsrc/native_methods.json','w'),indent=2)
    print('\n已保存 native_methods.json')
