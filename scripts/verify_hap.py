#!/usr/bin/env python3
"""HAP 产物级符号与完整性断言（纯 Python 标准库，不入 HAP，不影响运行时行为）。

用法：
  python3 scripts/verify_hap.py [path/to/entry-default-unsigned.hap]
默认检查 entry/build/default/outputs/default/entry-default-unsigned.hap。

借鉴 ohos_mpvMediaPlayer 的 verify_hap.py 思路：编译成功后直接对 HAP 内容做断言，
防止漏打包原生库、ABI 错配、jvm-host 类或第三方 jar 缺失等只在真机才暴露的问题。
"""
import io
import json
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_HAP = ROOT / "entry/build/default/outputs/default/entry-default-unsigned.hap"
HAP = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_HAP

# 关键原生库：漏掉任意一个都会导致对应运行时不可用
REQUIRED_SOS = [
    "libmpv.so", "libmpv_wrapper.so", "libqjs_napi.so",
    "libjvm_napi.so", "libnode.so", "libcatvod_node_napi.so",
    "libpython3.12.so", "libpython_napi.so",
    "libdexvm_napi.so", "libdexvm_bridge.so", "libgo_dex2jar.so",
    "libmem_napi.so", "libaki_jsbind.so", "libawdm-v8.so",
    "jre/lib/server/libjvm.so",
]
# 自主 NAPI 模块必须保留模块注册符号（字符串表即存在，无需外部 nm）
NAPI_SOS = [
    "libqjs_napi.so", "libjvm_napi.so", "libpython_napi.so",
    "libcatvod_node_napi.so", "libdexvm_napi.so", "libmpv_wrapper.so",
    "libmem_napi.so",
]
SYMBOL_CHECKS = {
    "libmpv.so": ["mpv_create"],
    "jre/lib/server/libjvm.so": ["JNI_CreateJavaVM"],
    "libpython3.12.so": ["Py_Initialize"],
    "libqjs_napi.so": ["__napiBridge"],
}

failures = []
passes = 0


def check(name, condition, detail=""):
    global passes
    if condition:
        passes += 1
        print(f"PASS  {name}")
    else:
        failures.append(f"{name}: {detail}")
        print(f"FAIL  {name}  {detail}")


if not HAP.exists():
    print(f"FAIL  HAP not found: {HAP}")
    sys.exit(1)

with zipfile.ZipFile(HAP) as z:
    names = set(z.namelist())
    check("HAP 是合法 zip", z.testzip() is None)

    # 1. 版本号与 AppScope/app.json5 一致
    app_json5 = (ROOT / "AppScope/app.json5").read_text(encoding="utf-8")
    want_code = re.search(r'"versionCode"\s*:\s*(\d+)', app_json5)
    want_name = re.search(r'"versionName"\s*:\s*"([^"]+)"', app_json5)
    pack = json.loads(z.read("pack.info").decode("utf-8"))
    got = pack["summary"]["app"]["version"]
    check("pack.info 版本一致",
          want_code is not None and want_name is not None
          and got["code"] == int(want_code.group(1))
          and got["name"] == want_name.group(1),
          f"pack.info={got}, app.json5={want_code}/{want_name}")

    # 2. ABI 与关键 so
    so_entries = [n for n in names if n.endswith(".so")]
    abi_dirs = sorted({n.split("/")[1] for n in so_entries if n.startswith("libs/") and len(n.split("/")) > 2})
    check("仅 arm64-v8a ABI", abi_dirs == ["arm64-v8a"], f"ABI={abi_dirs}")
    missing = [s for s in REQUIRED_SOS if "libs/arm64-v8a/" + s not in names]
    check("关键原生库齐全（%d）" % len(REQUIRED_SOS), len(missing) == 0, f"缺少 {missing}")

    # 3. 符号断言（直接查 ELF 字符串表，跨平台零依赖）
    missing_syms = []
    for so in NAPI_SOS:
        blob = z.read("libs/arm64-v8a/" + so)
        if b"napi_module_register" not in blob:
            missing_syms.append(so + ":napi_module_register")
    for so, syms in SYMBOL_CHECKS.items():
        blob = z.read("libs/arm64-v8a/" + so)
        for sym in syms:
            if sym.encode("ascii") not in blob:
                missing_syms.append(so + ":" + sym)
    check("关键原生符号存在", len(missing_syms) == 0, f"缺失 {missing_syms}")

    # 3b. 瘦身/关键运行时资产断言（防止 libnode 回退未裁剪版、JRE/python 资产损坏）
    node_entry = "libs/arm64-v8a/libnode.so"
    if node_entry in names:
        node_size = z.getinfo(node_entry).file_size
        check("libnode.so 为裁剪版（85,453,440 B）", node_size == 85453440,
              f"实际 {node_size} B（未裁剪版约 126,809,264 B）")
    jre_modules = [n for n in names if n.endswith("/jre/lib/modules")]
    modules_size = z.getinfo(jre_modules[0]).file_size if len(jre_modules) == 1 else 0
    check("JRE jre/lib/modules 存在且完整", len(jre_modules) == 1 and modules_size >= 30 * 1024 * 1024,
          f"entries={jre_modules}, size={modules_size}")
    py_entries = [n for n in names if n.endswith("python312.zip")]
    py_ok = False
    py_detail = ""
    if len(py_entries) == 1:
        try:
            with zipfile.ZipFile(io.BytesIO(z.read(py_entries[0]))) as pz:
                py_names = pz.namelist()
                py_ok = pz.testzip() is None and len(py_names) >= 1000
                py_detail = f"entries={len(py_names)}"
        except Exception as e:
            py_detail = str(e)
    else:
        py_detail = f"entries={py_entries}"
    check("python312.zip 存在且可解压", py_ok, py_detail)

    # 4. jvm-host 类与第三方 jar
    hiker_classes = [n for n in names if n.startswith("resources/resfile/jvm-host/hiker/") and n.endswith(".class")]
    check("jvm-host hiker 类齐全", len(hiker_classes) >= 40, f"实际 {len(hiker_classes)} 个")
    for jar in ["rhino-1.7.13.jar", "jsoup-1.9.2.jar"]:
        check("jvm-host 依赖 " + jar, "resources/resfile/jvm-host/lib/" + jar in names)

    # 5. 签名与文件名一致（HAP 签名块位于中央目录之前，标记为 "<hap sign block>"）
    with open(HAP, "rb") as fp:
        fp.seek(0, 2)
        total = fp.tell()
        fp.seek(max(0, total - 4 * 1024 * 1024))
        tail = fp.read()
    has_sig_block = b"<hap sign block>" in tail
    is_signed = "signed" in HAP.name and "unsigned" not in HAP.name
    check("签名文件与产物名一致", has_sig_block == is_signed,
          f"文件名={HAP.name}, 签名块={has_sig_block}")

    print(f"\nHAP entries={len(names)}, so={len(so_entries)}, size={HAP.stat().st_size / 1048576:.1f} MiB")
    print(f"Verify HAP: {passes} PASS, {len(failures)} FAIL")
    if failures:
        for f in failures:
            print("  - " + f)
        sys.exit(1)
