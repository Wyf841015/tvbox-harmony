# newwex.json 解析方案梳理（2026-12-06）

## 一、问题的本质

目标配置 `https://9280.kstore.vip/newwex.json`：

```
98 个源，全部 api = csp_XXXGuard
配置级一条 spider：http://oss4liview.moji.com/.../a05377bbe4c01194334e5c49c462436b.jpg;md5;
```

这个 jar 我已完全解开：

```
jar (1064835B)
 └ assets/wexshinidie.guard   1000981B   ← S-box 单字节替换加密（已逆出，表固定）
    └ payload.zip
       ├ classes.dex           2181088B   ← 1206 个类，全部 spider 逻辑在这里
       ├ libwex_v7.so / v8.so
       └ META-INF/MANIFEST.MF
```

**关键事实：jar 里没有一行 JS，全是 Java 字节码。**

所以这 98 个源本质上是「用 Java 写的 spider」，解析它们只有两条路：

| 路径 | 做法 | 本质 |
|---|---|---|
| **A 静态推导** | 从 DEX 抽字符串常量 → 猜出站点 + CSS/JSON 规则 | 不执行代码，只读字面量 |
| **B 真执行** | 用 dexvm 在鸿蒙上跑字节码 | 需要完整 VM 语义 + 库覆盖 |

---

## 二、A 路线的实测天花板：约 8-10 / 98

已实现并实测（Node 离线跑同款逻辑）：

| 能力 | 状态 | 实测 |
|---|---|---|
| DEX 字符串抽取 | ✅ | 1206 类 / 313ms / 240 类有线索 |
| 站点域名归一化 | ✅ | 160 → 125 个真实站点根 |
| 父类规则继承 | ✅ | 54 个类拿到父类规则 |
| HTML 结构探测 | ✅ | 6 个源探通（MacCMS 系） |
| JSON API 探测 | ✅ | 豆瓣 2 个源（需微信小程序 UA） |
| 反爬处理 | ✅ | 多 UA + Referer + 客户端身份还原 |

**为什么上不去**：

1. **80 个源的规则根本不在 DEX 里**
   - `csp_WexAppV7Guard`（6 源）：只有 JSON 字段名，接口地址从 `ext.config` 远程取
   - `csp_BiliGuard`（7 源）：`/x/web-interface/wbi/*` 需要运行时算 wbi 签名
   - 大量源：域名/路径由字符串拼接在运行时生成，静态读不到

2. **源不是 98 个独立站点**，而是按 spider 类去重后约 35 条规则，且大部分共用一个类、只有 ext 不同

3. **探测依赖站点结构规整**，遇到 SPA / 强反爬 / 域名已死就无解

**结论：A 路线已到天花板，再优化也只能到 10 个左右。**

---

## 三、B 路线的真实进展（今天）

### 修复的关键 bug

`interpret.rs` 的 `NewInstance` 用 `vec![JValue::Null; n]` 初始化所有字段，
而另一个入口 `alloc_instance` 用的是 `default_of(ty)`（正确的）。

结果：**所有基本类型字段（Z/I/J/F/D）读出来都是 Null**，整数比较/算术语义全错。
jsoup 的 `CharacterReader` 的 pos/len/eof 全部失效 → 抛
`"Unexpected count of entities loaded"`（= 之前的 `Uncaught(597)`）。

### 修复后的效果

```
修复前：<init> ok → homeContent ERR Uncaught(597)     ← 死循环在解析阶段
修复后：<init> ok → [okhttp] GET https://www.hjzhencai.top → 真实网络请求发出！
```

**这是从"完全跑不动"到"真正执行业务逻辑"的分水岭。**

### 当前卡点链（线性推进）

```
✅ <init> ok
✅ 字段零初始化（今天修的）
✅ 发出真实 HTTP GET
✅ StringReader.skip(J)J            ← 已补
❌ String.<init>([III)V             ← 待补（String(int[] codePoints, int offset, int count)）
❓ 未知数量
```

---

## 四、必须做的事（B 路线，按依赖顺序）

### 第 1 层：VM 语义（已基本可用）

- [x] DEX 解析（1206 类）
- [x] 指令执行（IfOp/IfZ/IGet/IPut/invoke 等）
- [x] 字段零初始化 ← **今天修的关键**
- [x] `DEXVM_AUTO_STUB`（未知类自动建 stub）
- [ ] 异常语义 / 多线程 / 泛型桥接（未验证）

### 第 2 层：库覆盖（长尾，当前 434 个 shim）

| 库 | 已注册 | 状态 |
|---|---|---|
| java.* (jdk_shims) | 208 | 持续补 |
| okhttp | 61 | 能发请求了 |
| gson | 98 | 未验证 |
| android | 55 | UI 相关，spider 用不到 |
| net | 12 | 走 ureq 真 HTTP |

**payload 引用 391 个外部类**，其中：
- dexvm 内置 471 个
- 项目 shim 补了 178 个
- **仍缺约 178 个类**（多为 android UI / media，spider 路径大多用不到）

### 第 3 层：真机移植（未开始）

- [ ] aarch64-unknown-linux-ohos 交叉编译
- [ ] NAPI 三层链路（已通，6.8MB .so）
- [ ] 真机上的 TLS/DNS
- [ ] 与 ArkTS 层的数据交换

---

## 五、成本估算与建议

### 关键判断：这是线性推进，不是死胡同

每补 1 个 shim 就前进一段，今天 1 个 VM bug + 5 个 shim 已经推到了发 HTTP 请求。
**一条执行路径只走几十个方法**，不是要补 178 个类的全部方法。

### 建议做法：先做「可行性探测」

**连续补 shim 直到 `homeContent` 能完整跑通，统计总共补了多少个。**

判据：
- **< 20 个** → 值得做完，B 路线可行
- **20 ~ 50 个** → 能做，但要有耐心，建议只覆盖高频源类型
- **> 50 个** → 说明这条路成本过高，重新评估

### 时间预估

- 可行性探测（跑到 homeContent 通）：**1-2 小时**
- 如果可行，完整覆盖 98 个源：**需要按 spider 类分批验证**

---

## 六、当前代码状态

```
/vol3/1000/hermes/tvbox-harmony/scripts/dexvm-poc/
  vendor/dexvm/          ← fork，含 DEXVM_AUTO_STUB + 字段初始化修复 + 两处 trace
  src/jdk_shims.rs       ← 213 个 shim（含新增 StringReader skip/close/mark/reset）
  src/okhttp_shims.rs    ← 61 个，能真实发 HTTP
  src/bin/spidertest.rs  ← 入口：DEXVM_DEX=<dex> ./spidertest 'Lcom/.../Xxx;'

环境变量：
  DEXVM_AUTO_STUB=1       未知类自动建 stub
  DEXVM_TRACE=1           指令级 trace
  DEXVM_TRACE_IGET=1      实例字段读写 trace
  DEXVM_TRACE_ALLOC=1     对象分配 trace
```

**A 路线产物**（已提交，可用于结构规整的站）：
- `WexDecrypt.ets` / `DexStrings.ets` / `RuleProbe.ets` / `JsonProbe.ets` / `GuardAutoRule.ets`
- 覆盖约 8-10 个源
