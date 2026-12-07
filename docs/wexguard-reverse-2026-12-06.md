# wexguard.so 逆向报告（2026-12-06）

对象：`9280.kstore.vip/newwex.json` 全局 spider 指向的伪装 JAR
`http://oss4liview.moji.com/thd_file/2026/12/05/a05377bbe4c01194334e5c49c462436b.jpg`（1MB，`PK` 头）

## JAR 结构

| 条目 | 大小 | 说明 |
|---|---|---|
| `classes.dex` | 40408B | **明文**，几百个 `com.github.catvod.spider.*Guard` 薄壳类 |
| `assets/wexguard_v7.so` | 48364B | AArch64 native |
| `assets/wexguard_v8.so` | 48680B | AArch64 native |
| `assets/wexshinidie.guard` | 1000981B | **强加密 payload**（真实 spider 实现） |

## 已攻克的解密层

### 第 1 层：`.datadiv_decode`（字符串混淆）

`wexguard_v8.so` 只有一个导出函数 `JNI_OnLoad` + 一个 11248 字节的
`.datadiv_decode13231345836634018836`（`.data` 段字符串就地解密）。

用 Unicorn 模拟执行该函数即可 dump 出明文 `.data`（见 `decode_datadiv.py`）：

- ELF64 Phdr 解析：`p_offset`@+8、`p_vaddr`@+16、`p_filesz`@**+32**（易误取 p_paddr）
- 映射需按页对齐，否则两个 LOAD 段（0x0/44208B 与 0xbce0）重叠报 UC_ERR_ARG
- 需设置 `TPIDR_EL0` 指向可写页（`__stack_chk` 读 `[tpidr+40]`）

解出明文：`dalvik/system/DexClassLoader`、`loadClass`、`com.github.catvod.spider.ProxyOrigin`、
`com.github.catvod.spider.`、`Guard`、`java/io/FileInputStream`、`sharedb`、`config.db`、`getCodeCacheDir` 等。

### 第 2 层：XOR 0x50

`.data` 里另一批"乱码"是 XOR 0x50 编码：

```
'3?=~79$8%2~31$&?4~#' ^ 0x50 == 'com.github.catvod.spider.'
```

即：字符串先经 `.datadiv_decode`，再 XOR 0x50 才是最终明文。

### JNI_OnLoad 行为（Unicorn 全模拟）

修正两个坑后可完整跑通（见 `emu_jni_full.py`）：

1. `JNI_GetEnv` 的输出参数是 **x1**（`GetEnv(vm, void** penv, version)`），不是 x3
2. 内部辅助函数 `0x1530` 会以 null 实参解引用，需塞一个有效缓冲区

跑通结论：**JNI_OnLoad 只调用一次 `FindClass("...ProxyOrigin")`，不做 RegisterNatives**。
native 方法（`getSpider(Ljava/lang/Object;Ljava/lang/String;)Ljava/lang/Object;`）的注册不在此函数内。

## 未攻克：payload 强加密

`assets/wexshinidie.guard`（1MB）统计特征：

- 熵 7.904–7.938，按 4KB 分块熵一致（非 ECB 分块特征）
- 字节分布接近均匀（每字节 ~0.5%），无高频 `0x5f`
- 单字节 XOR 全 256 key 穷举均不产生 `dex\n` / `SQLite` / `PK` 魔数

→ 属 **AES/RC4 类强加密**，需定位 native 解密函数与密钥派生，尚未完成。

## 架构结论（关键判断）

调用链：`Guard` 薄壳类 → native `getSpider` → JNI 调 `wexguard.so` → 解密 payload →
`DexClassLoader` 加载为 `sharedb/config.db` → 反射创建真实 spider。

**这条链需要：ART（执行 Java DEX）+ JNI（调 so）+ DexClassLoader。**

- 鸿蒙无 ART
- 项目 dexvm 无 JNI bridge（实测 4/4 全部报
  `native method getSpider ... has no JNI bridge (JNI unsupported)`）

→ **即使把 payload 解密成明文 DEX，也无法执行**。逆向解密的产出上限是"拿到 Java 源码供移植"，
不是"能直接跑起来"。1MB payload 内含数百个 spider 的 Java 实现，逐个人工移植不现实。

## 建议路线

1. 这批 `csp_*Guard` 源归为当前架构不可解析（与 dexvm/XBPQ/drpy 无关）
2. 同批站点优先找 **drpy(JS) 规则版** 或 **csp_XBPQ** 版本 —— 这两类项目已能跑
3. 结论须区分"引擎能力"与"外部运行时依赖未满足"，in报告里不能当作 bug

## 复现

```bash
# 1. 下载伪装 JAR、解出 so 与 dex
# 2. 解 .datadiv_decode
python3 scripts/wexguard_reverse/decode_datadiv.py
# 3. 全模拟 JNI_OnLoad（含 fake JavaVM/JNIEnv）
python3 scripts/wexguard_reverse/emu_jni_full.py
```
