# csp_*Guard 源解析可行性 — 完整实测结论（第 2 阶段）

## 一、已完全攻克（可复现）

### 1. wexguard.so 三层字符串解密
- `.init_array`（唯一 entry）→ `.datadiv_decode13231345836634018836`（0x1a44）解密 `.data`
- 第二层 XOR 0x50：`3?=~79$8%2~31$&?4~#` ^ 0x50 == `com.github.catvod.spider.`
- 脚本：`scripts/wexguard_reverse/decode_datadiv.py`

### 2. native 方法表（JNI 精确模拟捕获）

**关键**：必须先跑 `.datadiv_decode` 再跑 `JNI_OnLoad`，否则捕获到的是加密态字符串。
JNIEnv 函数表索引：`RegisterNatives`=**215**、`FindClass`=6、`GetMethodID`=33、`NewStringUTF`=167；
`JNI_GetEnv(vm, void** penv, ver)` 的**输出参数是 x1 而非 x3**。

| 方法 | 签名 | so 地址 |
|---|---|---|
| `proxyInvoke` | `(Object,Object)->Object[]` | 0x4634 |
| `getSpider` | `(Object,String)->Object` | 0x4f90 |
| `getLoader` | `(Object)->Object` | 0x5894 |

脚本：`scripts/wexguard_reverse/emu_jni_reg.py`

### 3. Java 层结构（androguard 全反编译）

```
Init.init(Context)
  → this.app = context
  → this.dexLoader = DexNative.getLoader(context)       // native

Init.getSpider(String host)    // static synchronized
  → loader = Init.loader()                              // 返回上面的 DexClassLoader
  → Spider = (Spider) DexNative.getSpider(loader, host) // native

Init.proxyInvoke(Map) → DexNative.proxyInvoke(loader, map)
```

`Init` 其余方法无解密逻辑：
- `deleteFilesWithFeature(dir, feature)` → 删目录内匹配特征的文件
- `generateRandomString(n)` → `a-z0-9` 随机串
- `DexNative` 是纯 native 容器（`<clinit>` 加载 libDexNative.so）

### 4. payload 解密**不在** so 里（实测证据）

- `.init_array` 只有一个 entry，指向 `.datadiv_decode`
- `getLoader`(0x5894→0x61bc) 反汇编全是 JNI 调用（File/FileInputStream/OutputStream/read/write）
  和 `time`/`localtime`/`strftime("%Y%m%d")`/`atoi`/`malloc`/`strcpy`（构造缓存路径）
  —— **无内部数据处理循环、无内部函数调用（只有 blr 到 env）**
- 全 so 10087 条指令：`strb` 281、`eor` 392，**全部落在 `.datadiv_decode`(0x1a44–0x4634)**
- 无 AES S-box / SHA 常量 / RC4 256 表 / base64 表 / ChaCha sigma；v7 与 v8 同样没有

### 5. payload `assets/wexshinidie.guard` 是强加密

| 检测 | 结果 |
|---|---|
| 大小 | 1000981B |
| 熵 | 7.994（4KB 分块 7.904–7.938 均匀） |
| 可打印字符比 | 36.4%（随机基线 ~37%；正常 DEX 对照 40.9%、熵 5.15） |
| DEX 特征串 | `Ljava/lang/String;` / `Lcom/github/catvod/spider/` / `<init>` / `SourceFile` **0 命中** |
| DEX header 解析 | file_size/hdr_size/endian 全部非法（2511976861 / 0x959703b9 / 0x55f007af） |
| 单字节 XOR 256 穷举 | 无一产生 `dex\n`/`PK`/`SQLite`/`gzip` |
| 头 4/8/16/32 字节当循环 key | 无效 |
| 常数加减 / bit 反转 | 无效 |
| 16 字节块重复 | 7 / 62561（非 ECB） |

## 二、根本结论

**wexguard.so 只是 JNI 编排层**：构造缓存目录 → 从 assets 取文件 → 交给 DexClassLoader → 反射 `loadClass`。
它**不解密 payload、不含 spider 逻辑、不含任何后端 URL**。

`.data` 完整字符串表里**没有任何域名/IP/密钥**，只有类名、JNI 方法签名、
`DexClassLoader`/`ProxyOrigin`/`DexNative`/`Init`/`InitOrigin` 等。

因此：

> payload 的解密能力由**宿主环境**（特定 catvod SDK 分支 / 特定 TVBox 运行时）提供，
> 本项目无法在鸿蒙侧独立完成解密。
> 且即便解密成明文 DEX，仍需 **ART + JNI + DexClassLoader** 才能执行：
> 鸿蒙无 ART，项目 dexvm 无 JNI bridge（实测 4/4 `has no JNI bridge`）。

逆向此路径的产出上限仅为"拿到 Java 源码供移植"，而 1MB payload 内含数百个 spider 实现。

## 三、三条可行路线

### A. 筛出同站点的非 Guard 源（最省力，建议优先）
Guard 只是打包分发手段，同站点通常另有 drpy(JS) 版 / XBPQ 版配置，项目已能跑这两类。

### B. Android 真机后端（可行，中等工作量）
本机已连真机 `192.168.1.24:5555`（BLA-AL00 / Android 10 / **arm64-v8a**，与 so 架构匹配）。
- **B1 抓包取后端域名**：装开源 TVBox/FongMi → 导入该源 → 抓包 → 得到真实 API 域名与请求格式
  → 鸿蒙侧用普通 HTTP spider 复刻（**不需执行 Java**）
- **B2 自建执行后端**：最小 Android app（catvod SDK + DexClassLoader + 反射 `Init.getSpider`）
  + HTTP 服务暴露给鸿蒙，鸿蒙只做 UI 与转发

### C. 真机动态 dump（能真正拿明文，门槛最高）
frida hook `DexNative.getLoader` / `getSpider`，dump DexClassLoader 实际加载的内存镜像。
前提：root 或重打包注入 frida-gadget（BLA-AL00 未 root 时需重打包宿主 APK）。

## 四、复现

```bash
python3 scripts/wexguard_reverse/decode_datadiv.py   # 第 1 层 .data 字符串解密
python3 scripts/wexguard_reverse/emu_jni_reg.py      # JNI 全模拟 + native 方法表捕获
```
