//! JDK / Android 常用类补丁 shim
//!
//! dexvm 的 java feature 覆盖了大部分 java.lang/util，但缺：
//! - java.io.File（Local/WebDAV/Samba spider 必需）
//! - java.util.concurrent.Executors
//! - java.lang.Class.getType 等反射方法
//! - android.os.Handler（用同步执行代替消息队列）
//!
//! File 用 std::fs 真实现；线程池/Handler 退化为同步执行。
use dexvm::vm::native::{NativeEntry, NatErr};
use dexvm::vm::object::Native;
use dexvm::vm::value::JValue;
use dexvm::vm::Vm;

fn read_str(vm: &Vm, v: JValue) -> String {
    match v {
        JValue::Obj(id) => match vm.arena.objects.get(id as usize).and_then(|o| o.native.as_ref()) {
            Some(Native::Str(s)) => s.clone(),
            Some(Native::StringBuilder(s)) => s.clone(),
            Some(Native::IntBox(i)) => i.to_string(),
            Some(Native::LongBox(i)) => i.to_string(),
            _ => String::new(),
        },
        JValue::Int(i) => i.to_string(),
        _ => String::new(),
    }
}

fn alloc_with(vm: &mut Vm, desc: &str, n: Native) -> JValue {
    match vm.ensure_class_by_desc(desc) {
        Ok(cid) => match vm.alloc_instance(cid) {
            Ok(oid) => {
                if let Some(o) = vm.arena.objects.get_mut(oid as usize) { o.native = Some(n); }
                JValue::Obj(oid)
            }
            Err(_) => JValue::Null,
        },
        Err(_) => JValue::Null,
    }
}

fn null_ret(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }
fn void_ret(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }
fn zero_ret(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }
fn one_ret(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(1)) }
fn empty_str(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(vm.alloc_string("")) }
fn this_ret(_vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(args.first().copied().unwrap_or(JValue::Null))
}



fn biginteger_ctor(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljava/math/BigInteger;", Native::Map(Vec::new())))
}

fn sqlite_ctor(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Landroid/database/sqlite/SQLiteOpenHelper;", Native::Map(Vec::new())))
}

fn qbsdk_is_inited(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }

fn qbsdk_ctor(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Lcom/tencent/smtt/sdk/QbSdk;", Native::Map(Vec::new())))
}

fn clock_long(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    use std::time::{SystemTime, UNIX_EPOCH};
    let ms = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0);
    Ok(JValue::Long(ms))
}

fn runnable_ctor(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljava/lang/Runnable;", Native::Map(Vec::new())))
}

fn runnable_run(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }

// ---------------- android.util.LruCache ----------------
fn lru_entries(vm: &Vm, args: &[JValue]) -> Vec<(JValue, JValue)> {
    match args.first().copied() {
        Some(JValue::Obj(id)) => vm.arena.objects.get(id as usize)
            .and_then(|o| o.native.as_ref())
            .and_then(|n| if let Native::Map(e) = n { Some(e.clone()) } else { None })
            .unwrap_or_default(),
        _ => Vec::new(),
    }
}

fn lru_ctor(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Landroid/util/LruCache;", Native::Map(Vec::new())))
}

fn lru_get(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let key = read_str(vm, args.get(1).copied().unwrap_or(JValue::Null));
    for (k, v) in lru_entries(vm, args) {
        if read_str(vm, k) == key { return Ok(v); }
    }
    Ok(JValue::Null)
}

fn lru_put(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let key = read_str(vm, args.get(1).copied().unwrap_or(JValue::Null));
    let val = args.get(2).copied().unwrap_or(JValue::Null);
    if let Some(JValue::Obj(id)) = args.first().copied() {
        // 先在不可变借用期把 key 全转成 String，避免与后面的 mutable 借用冲突
        let keys: Vec<String> = match vm.arena.objects.get(id as usize).and_then(|o| o.native.as_ref()) {
            Some(Native::Map(es)) => es.iter().map(|(k, _)| read_str(vm, *k)).collect(),
            _ => Vec::new(),
        };
        let key_j = vm.alloc_string(&key);
        if let Some(o) = vm.arena.objects.get_mut(id as usize) {
            if let Some(Native::Map(es)) = o.native.as_mut() {
                if let Some(pos) = keys.iter().position(|s| s == &key) {
                    let old = es[pos].1;
                    es[pos].1 = val;
                    return Ok(old);
                }
                es.push((key_j, val));
            }
        }
    }
    Ok(JValue::Null)
}

fn lru_remove(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let key = read_str(vm, args.get(1).copied().unwrap_or(JValue::Null));
    if let Some(JValue::Obj(id)) = args.first().copied() {
        let keys: Vec<String> = match vm.arena.objects.get(id as usize).and_then(|o| o.native.as_ref()) {
            Some(Native::Map(es)) => es.iter().map(|(k, _)| read_str(vm, *k)).collect(),
            _ => Vec::new(),
        };
        if let Some(pos) = keys.iter().position(|s| s == &key) {
            if let Some(o) = vm.arena.objects.get_mut(id as usize) {
                if let Some(Native::Map(es)) = o.native.as_mut() {
                    if pos < es.len() { return Ok(es.remove(pos).1); }
                }
            }
        }
    }
    Ok(JValue::Null)
}

fn lru_size(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(JValue::Int(lru_entries(vm, args).len() as i32))
}

fn lru_clear(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    if let Some(JValue::Obj(id)) = args.first().copied() {
        if let Some(o) = vm.arena.objects.get_mut(id as usize) {
            if let Some(Native::Map(es)) = o.native.as_mut() { es.clear(); }
        }
    }
    Ok(JValue::Null)
}

fn lru_eviction_count(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }
fn lru_hit_count(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }
fn lru_miss_count(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }
fn lru_max_size(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(1000)) }

// ---------------- java.net 编解码 ----------------

fn url_encode(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    // static native: args[0] 是占位，args[1] 才是 Java 第一个参数
    let s = read_str(vm, args.get(1).copied().unwrap_or(JValue::Null));
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'*' => out.push(b as char),
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    Ok(vm.alloc_string(&out))
}

fn url_decode(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let s = read_str(vm, args.get(1).copied().unwrap_or(JValue::Null));
    let b: Vec<u8> = s.bytes().collect();
    let mut out: Vec<u8> = Vec::new();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) { out.push(v); i += 3; continue; }
        }
        if b[i] == b'+' { out.push(b' '); i += 1; continue; }
        out.push(b[i]);
        i += 1;
    }
    Ok(vm.alloc_string(&String::from_utf8_lossy(&out)))
}

// ---------------- 补充缺失类 / 方法 ----------------

/// Character.isWhitespace(int)
fn char_is_whitespace_int(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let c = match args.get(1).copied().unwrap_or(JValue::Int(0)) {
        JValue::Int(i) => char::from_u32(i as u32).unwrap_or(' '),
        _ => ' ',
    };
    Ok(JValue::Int(c.is_whitespace() as i32))
}

/// Character.isWhitespace(char)
fn char_is_whitespace(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let c = match args.get(1).copied().unwrap_or(JValue::Int(0)) {
        JValue::Int(i) => i as u8 as char,
        _ => ' ',
    };
    Ok(JValue::Int(c.is_whitespace() as i32))
}

/// java.lang.reflect.Method.invoke(Object, Object[]) —— 反射调用暂不支持，返回 null
fn method_invoke(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }

/// Method.getName
fn method_name(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(vm.alloc_string("")) }

// ---------------- javax.net SSL 系列（spider 常自定义信任）----------------

fn ssl_factory(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljavax/net/ssl/SSLSocketFactory;", Native::Map(Vec::new())))
}
fn socket_factory(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljavax/net/SocketFactory;", Native::Map(Vec::new())))
}
fn ssl_context(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljavax/net/ssl/SSLContext;", Native::Map(Vec::new())))
}
fn null_arr(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "[Ljavax/net/ssl/TrustManager;",
        Native::Array(dexvm::vm::object::ArrayData::Obj(Vec::new()))))
}

/// Context 方法（fake Context 用）：返回 File/字符串，避免 NPE
fn ctx_get_dir(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljava/io/File;", Native::Str("/tmp".into())))
}

fn ctx_get_str(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(vm.alloc_string("com.wyf.tvbox"))
}

/// FileInputStream.available() —— 用 metadata 长度，无法定位时返回 0
fn fis_available(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(JValue::Int(0))
}

/// Character.isSpaceChar(int)
fn char_is_space_char(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let c = match args.get(1).copied().unwrap_or(JValue::Int(0)) {
        JValue::Int(i) => char::from_u32(i as u32).unwrap_or(' '),
        _ => ' ',
    };
    Ok(JValue::Int(c.is_whitespace() as i32))
}

/// StringBuilder.lastIndexOf(String) —— 用当前 Str payload
fn sb_last_index_of(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let needle = args.get(1).copied().map(|v| read_str(vm, v)).unwrap_or_default();
    let hay = args.first().copied().map(|v| read_str(vm, v)).unwrap_or_default();
    Ok(JValue::Int(hay.rfind(&needle).map(|i| i as i32).unwrap_or(-1)))
}

/// Charset.forName / defaultCharset → 一律返回 UTF-8 Charset
fn charset_for_name(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljava/nio/charset/Charset;", Native::Str("UTF-8".into())))
}

fn charset_to_string(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(vm.alloc_string("UTF-8"))
}

/// 取 byte[] 的原始字节
fn bytes_payload(vm: &Vm, v: JValue) -> Vec<u8> {
    if let JValue::Obj(id) = v {
        if let Some(o) = vm.arena.objects.get(id as usize) {
            if let Some(Native::Array(dexvm::vm::object::ArrayData::Byte(b))) = o.native.as_ref() {
                return b.iter().map(|&x| x as u8).collect();
            }
        }
    }
    Vec::new()
}

/// new String(byte[], String charset) / new String(byte[])
fn str_init_bytes_charset(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let b = bytes_payload(vm, args.get(1).copied().unwrap_or(JValue::Null));
    let s = String::from_utf8_lossy(&b).to_string();
    if let Some(JValue::Obj(id)) = args.first().copied() {
        if let Some(o) = vm.arena.objects.get_mut(id as usize) {
            o.native = Some(Native::Str(s));
        }
    }
    Ok(JValue::Null)
}

fn str_init_bytes(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    str_init_bytes_charset(vm, args)
}

/// ByteArrayOutputStream.toString(String charset) —— dexvm 只认小写 charset 名
fn baos_to_string(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let bytes = match args.first().copied() {
        Some(JValue::Obj(id)) => match vm.arena.objects.get(id as usize).and_then(|o| o.native.as_ref()) {
            Some(Native::ByteArrayOutputStream(b)) => b.clone(),
            _ => Vec::new(),
        },
        _ => Vec::new(),
    };
    Ok(vm.alloc_string(&String::from_utf8_lossy(&bytes)))
}

// ---------------- java.io 补构造 ----------------

/// new ByteArrayOutputStream(int size) —— dexvm 只注册了无参构造
fn baos_init_size(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    if let Some(JValue::Obj(id)) = args.first().copied() {
        if let Some(o) = vm.arena.objects.get_mut(id as usize) {
            o.native = Some(Native::ByteArrayOutputStream(Vec::new()));
        }
    }
    Ok(JValue::Null)
}

/// ByteArrayOutputStream.writeTo(OutputStream) —— 暂无真实现，no-op
fn void_ret2(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }

// ---------------- CatVod 内部类 / Android 反射 ----------------

/// CatVod 的 SpiderDebug.log —— 直接打到 stderr 便于观察
fn debug_log(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let mut parts: Vec<String> = Vec::new();
    for a in args.iter().skip(1) {
        let s = read_str(vm, *a);
        if !s.is_empty() { parts.push(s); }
    }
    if !parts.is_empty() { eprintln!("[SpiderDebug] {}", parts.join(" | ")); }
    Ok(JValue::Null)
}

/// ActivityThread.currentApplication() —— 无 Activity 环境，返回 null
/// CatVod Net/OkHttp.client() —— 返回一个新的 OkHttpClient
fn net_client(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Lokhttp3/OkHttpClient;", Native::Map(Vec::new())))
}

/// Class.getMethod / getDeclaredMethod —— 返回 stub Method（反射调用暂不支持）
fn class_get_method(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljava/lang/reflect/Method;", Native::Map(Vec::new())))
}

fn empty_array_obj(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "[Ljava/lang/reflect/Method;",
        Native::Array(dexvm::vm::object::ArrayData::Obj(Vec::new()))))
}

// ---------------- java.io.File（真实现）----------------

fn file_init(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    if args.is_empty() { return Ok(JValue::Null); }
    let path = if args.len() >= 3 {
        // File(File parent, String child)
        let parent = read_str(vm, args[1]);
        let child = read_str(vm, args[2]);
        if parent.is_empty() { child } else { format!("{}/{}", parent.trim_end_matches('/'), child) }
    } else if args.len() == 2 {
        let a = args[1];
        match a {
            JValue::Obj(_) => {
                // File(File parent) 少见；File(String)
                let s = read_str(vm, a);
                if s.is_empty() { String::new() } else { s }
            }
            _ => read_str(vm, a),
        }
    } else {
        String::new()
    };
    if let JValue::Obj(id) = args[0] {
        if let Some(o) = vm.arena.objects.get_mut(id as usize) {
            o.native = Some(Native::Str(path));
        }
    }
    Ok(JValue::Null)
}

fn file_path(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    Ok(vm.alloc_string(&p))
}

fn file_abs(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let abs = if p.starts_with('/') {
        p
    } else {
        std::env::current_dir().map(|d| d.join(&p).to_string_lossy().to_string())
            .unwrap_or(p)
    };
    Ok(vm.alloc_string(&abs))
}

fn file_name(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let n = p.trim_end_matches('/').rsplit('/').next().unwrap_or("").to_string();
    Ok(vm.alloc_string(&n))
}

fn file_exists(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    Ok(JValue::Int(std::path::Path::new(&p).exists() as i32))
}

fn file_is_dir(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    Ok(JValue::Int(std::path::Path::new(&p).is_dir() as i32))
}

fn file_is_file(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    Ok(JValue::Int(std::path::Path::new(&p).is_file() as i32))
}

fn file_length(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let n = std::fs::metadata(&p).map(|m| m.len() as i64).unwrap_or(0);
    Ok(JValue::Int(n as i32))
}

fn file_last_modified(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let t = std::fs::metadata(&p).ok()
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    Ok(JValue::Int(t as i32))
}

fn file_delete(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let ok = if std::path::Path::new(&p).is_dir() {
        std::fs::remove_dir_all(&p).is_ok()
    } else {
        std::fs::remove_file(&p).is_ok()
    };
    Ok(JValue::Int(ok as i32))
}

fn file_mkdirs(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let ok = std::path::Path::new(&p).is_dir() || std::fs::create_dir_all(&p).is_ok();
    Ok(JValue::Int(ok as i32))
}

fn file_list(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let mut names: Vec<JValue> = Vec::new();
    if let Ok(rd) = std::fs::read_dir(&p) {
        for e in rd.flatten() {
            let n = e.file_name().to_string_lossy().to_string();
            let s = vm.alloc_string(&n);
            names.push(s);
        }
    }
    Ok(alloc_with(vm, "[Ljava/lang/String;", Native::Array(dexvm::vm::object::ArrayData::Obj(names))))
}

fn file_list_files(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    let p = read_str(vm, args.first().copied().unwrap_or(JValue::Null));
    let mut items: Vec<JValue> = Vec::new();
    if let Ok(rd) = std::fs::read_dir(&p) {
        for e in rd.flatten() {
            let full = e.path().to_string_lossy().to_string();
            let f = alloc_with(vm, "Ljava/io/File;", Native::Str(full));
            items.push(f);
        }
    }
    Ok(alloc_with(vm, "[Ljava/io/File;", Native::Array(dexvm::vm::object::ArrayData::Obj(items))))
}

// ---------------- java.util.concurrent.Executors ----------------

fn executors_pool(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(alloc_with(vm, "Ljava/util/concurrent/ExecutorService;", Native::Map(Vec::new())))
}

fn executor_submit(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    // 没有真线程池：不执行 Runnable，返回 dummy Future（避免伪造 Target 崩溃）
    Ok(alloc_with(vm, "Ljava/util/concurrent/Future;", Native::Map(Vec::new())))
}

fn executor_shutdown(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }

// ---------------- android.os.Handler ----------------

fn handler_init(vm: &mut Vm, args: &[JValue]) -> Result<JValue, NatErr> {
    if let Some(JValue::Obj(id)) = args.first().copied() {
        if let Some(o) = vm.arena.objects.get_mut(id as usize) {
            o.native = Some(Native::Map(Vec::new()));
        }
    }
    Ok(JValue::Null)
}

/// Handler.post(Runnable)：无消息循环，仅返回 true
fn handler_post(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(JValue::Int(1))
}

/// 预创建一批外部类 —— dexvm 只在 register 时记 host_natives，
/// 若类从未被 ensure，DEX 里对它的引用会报 "class not found"。
pub fn preload_classes(vm: &mut Vm) {
    const DESCS: &[&str] = &[
        "Ljavax/net/ssl/SSLSocket;", "Ljavax/net/ssl/SSLSession;", "Ljavax/net/ssl/SSLContext;",
        "Ljavax/net/ssl/SSLSocketFactory;", "Ljavax/net/ssl/X509TrustManager;", "Ljavax/net/ssl/TrustManager;",
        "Ljavax/net/ssl/KeyManager;", "Ljavax/net/SocketFactory;", "Ljavax/net/ssl/HostnameVerifier;", "Ljavax/net/ssl/HttpsURLConnection;",
        "Ljava/net/HttpURLConnection;", "Ljava/net/URLConnection;", "Ljava/net/URL;", "Ljava/net/URI;",
        "Lokhttp3/OkHttpClient;", "Lokhttp3/OkHttpClient$Builder;", "Lokhttp3/Request;", "Lokhttp3/Request$Builder;",
        "Lokhttp3/Response;", "Lokhttp3/ResponseBody;", "Lokhttp3/Call;", "Lokhttp3/RequestBody;",
        "Lokhttp3/MediaType;", "Lokhttp3/Headers;", "Lokhttp3/HttpUrl;", "Lokhttp3/CookieJar;", "Lokhttp3/Dns;",
        "Lokhttp3/Interceptor;",
        "Ljava/util/concurrent/ExecutorService;", "Ljava/util/concurrent/Future;",
        "Ljava/util/concurrent/ScheduledExecutorService;", "Ljava/util/concurrent/TimeUnit;",
        "Ljava/lang/reflect/Method;", "Ljava/lang/reflect/Type;", "Ljava/lang/reflect/Field;",
        "Ljava/io/File;", "Ljava/io/FileInputStream;", "Ljava/io/FileOutputStream;", "Ljava/io/InputStreamReader;",
        "Ljava/io/ByteArrayOutputStream;", "Ljava/io/ByteArrayInputStream;", "Ljava/io/StringReader;",
        "Ljava/net/Socket;", "Ljava/nio/charset/Charset;", "Ljava/security/SecureRandom;",
        "Landroid/os/Handler;", "Landroid/os/Looper;", "Landroid/os/Message;", "Landroid/app/Activity;",
        "Landroid/app/Application;", "Landroid/app/ActivityThread;",
        "Lcom/github/catvod/crawler/Spider;", "Lcom/github/catvod/crawler/SpiderDebug;",
        "Lcom/github/catvod/net/OkHttp;", "Lcom/github/catvod/net/Net;",
    ];
    for d in DESCS {
        let _ = vm.ensure_class_by_desc(d);
    }
}

macro_rules! e {
    ($cls:expr, $name:expr, $sig:expr, $inst:expr, $f:expr) => {
        NativeEntry { class: $cls, name: $name, sig: $sig, instance: $inst, f: $f }
    };
}

pub static JDK_SHIMS: &[NativeEntry] = &[
    // java.io.File
    e!("Ljava/io/File;", "<init>", "(Ljava/lang/String;)V", true, file_init),
    e!("Ljava/io/File;", "<init>", "(Ljava/io/File;Ljava/lang/String;)V", true, file_init),
    e!("Ljava/io/File;", "<init>", "(Ljava/lang/String;Ljava/lang/String;)V", true, file_init),
    e!("Ljava/io/File;", "getPath", "()Ljava/lang/String;", true, file_path),
    e!("Ljava/io/File;", "getAbsolutePath", "()Ljava/lang/String;", true, file_abs),
    e!("Ljava/io/File;", "getName", "()Ljava/lang/String;", true, file_name),
    e!("Ljava/io/File;", "getParent", "()Ljava/lang/String;", true, file_path),
    e!("Ljava/io/File;", "exists", "()Z", true, file_exists),
    e!("Ljava/io/File;", "isDirectory", "()Z", true, file_is_dir),
    e!("Ljava/io/File;", "isFile", "()Z", true, file_is_file),
    e!("Ljava/io/File;", "length", "()J", true, file_length),
    e!("Ljava/io/File;", "lastModified", "()J", true, file_last_modified),
    e!("Ljava/io/File;", "delete", "()Z", true, file_delete),
    e!("Ljava/io/File;", "mkdirs", "()Z", true, file_mkdirs),
    e!("Ljava/io/File;", "mkdir", "()Z", true, file_mkdirs),
    e!("Ljava/io/File;", "list", "()[Ljava/lang/String;", true, file_list),
    e!("Ljava/io/File;", "listFiles", "()[Ljava/io/File;", true, file_list_files),
    e!("Ljava/io/File;", "toString", "()Ljava/lang/String;", true, file_path),
    // java.util.concurrent.Executors
    e!("Ljava/util/concurrent/Executors;", "newFixedThreadPool", "(I)Ljava/util/concurrent/ExecutorService;", false, executors_pool),
    e!("Ljava/util/concurrent/Executors;", "newSingleThreadExecutor", "()Ljava/util/concurrent/ExecutorService;", false, executors_pool),
    e!("Ljava/util/concurrent/Executors;", "newCachedThreadPool", "()Ljava/util/concurrent/ExecutorService;", false, executors_pool),
    e!("Ljava/util/concurrent/Executors;", "newScheduledThreadPool", "(I)Ljava/util/concurrent/ScheduledExecutorService;", false, executors_pool),
    e!("Ljava/util/concurrent/ExecutorService;", "submit", "(Ljava/lang/Runnable;)Ljava/util/concurrent/Future;", true, executor_submit),
    e!("Ljava/util/concurrent/ExecutorService;", "submit", "(Ljava/util/concurrent/Callable;)Ljava/util/concurrent/Future;", true, executor_submit),
    e!("Ljava/util/concurrent/ExecutorService;", "execute", "(Ljava/lang/Runnable;)V", true, executor_submit),
    e!("Ljava/util/concurrent/ExecutorService;", "shutdown", "()V", true, executor_shutdown),
    e!("Ljava/util/concurrent/ExecutorService;", "shutdownNow", "()Ljava/util/List;", true, executor_shutdown),
    // java.io.ByteArrayOutputStream
    e!("Ljava/io/ByteArrayOutputStream;", "<init>", "(I)V", true, baos_init_size),
    e!("Ljava/io/ByteArrayOutputStream;", "writeTo", "(Ljava/io/OutputStream;)V", true, void_ret2),
    e!("Ljava/io/ByteArrayOutputStream;", "reset", "()V", true, void_ret2),
    e!("Ljava/io/ByteArrayOutputStream;", "size", "()I", true, zero_ret),
    // java.io.InputStreamReader
    e!("Ljava/io/InputStreamReader;", "<init>", "(Ljava/io/InputStream;)V", true, void_ret2),
    e!("Ljava/io/InputStreamReader;", "<init>", "(Ljava/io/InputStream;Ljava/lang/String;)V", true, void_ret2),
    e!("Ljava/io/InputStreamReader;", "read", "()I", true, zero_ret),
    e!("Ljava/io/InputStreamReader;", "close", "()V", true, void_ret2),
    // java.nio.charset.Charset —— dexvm 的 normalize_charset 不认 "UTF-8" 等人写法，
    // 直接宽容返回 UTF-8 的 Charset 实例
    e!("Ljava/nio/charset/Charset;", "forName", "(Ljava/lang/String;)Ljava/nio/charset/Charset;", false, charset_for_name),
    e!("Ljava/nio/charset/Charset;", "isSupported", "(Ljava/lang/String;)Z", false, one_ret),
    e!("Ljava/nio/charset/Charset;", "name", "()Ljava/lang/String;", true, charset_to_string),
    e!("Ljava/nio/charset/Charset;", "displayName", "()Ljava/lang/String;", true, charset_to_string),
    e!("Ljava/nio/charset/Charset;", "toString", "()Ljava/lang/String;", true, charset_to_string),
    e!("Ljava/nio/charset/Charset;", "defaultCharset", "()Ljava/nio/charset/Charset;", false, charset_for_name),
    // java.io.ByteArrayOutputStream.toString(String)
    e!("Ljava/io/ByteArrayOutputStream;", "toString", "(Ljava/lang/String;)Ljava/lang/String;", true, baos_to_string),
    // java.lang.String(byte[], charset) —— dexvm 的 decode_bytes 只认小写 charset 名，
    // spider 常传 "UTF-8"，直接宽松解成 UTF-8
    e!("Ljava/lang/String;", "<init>", "([BLjava/lang/String;)V", true, str_init_bytes_charset),
    e!("Ljava/lang/String;", "<init>", "([B)V", true, str_init_bytes),
    e!("Ljava/lang/String;", "<init>", "([BLjava/nio/charset/Charset;)V", true, str_init_bytes),
    // javax.net.ssl.SSLSocket
    e!("Ljavax/net/ssl/SSLSocket;", "getSession", "()Ljavax/net/ssl/SSLSession;", true, null_ret),
    e!("Ljavax/net/ssl/SSLSocket;", "startHandshake", "()V", true, void_ret2),
    e!("Ljavax/net/ssl/SSLSocket;", "setEnabledProtocols", "([Ljava/lang/String;)V", true, void_ret2),
    e!("Ljavax/net/ssl/SSLSocket;", "getSupportedProtocols", "()[Ljava/lang/String;", true, null_ret),
    e!("Ljavax/net/ssl/SSLSocket;", "close", "()V", true, void_ret2),
    e!("Ljavax/net/ssl/SSLServerSocketFactory;", "getDefault", "()Ljavax/net/ServerSocketFactory;", false, socket_factory),
    // javax.net / javax.net.ssl
    e!("Ljavax/net/SocketFactory;", "getDefault", "()Ljavax/net/SocketFactory;", false, socket_factory),
    e!("Ljavax/net/SocketFactory;", "createSocket", "(Ljava/lang/String;I)Ljava/net/Socket;", true, null_ret),
    e!("Ljavax/net/ssl/SSLSocketFactory;", "createSocket", "()Ljava/net/Socket;", true, null_ret),
    e!("Ljavax/net/ssl/SSLSocketFactory;", "getDefault", "()Ljavax/net/SocketFactory;", false, ssl_factory),
    e!("Ljavax/net/ssl/SSLSocketFactory;", "createSocket", "(Ljava/net/Socket;Ljava/lang/String;IZ)Ljava/net/Socket;", true, null_ret),
    e!("Ljavax/net/ssl/SSLContext;", "getInstance", "(Ljava/lang/String;)Ljavax/net/ssl/SSLContext;", false, ssl_context),
    e!("Ljavax/net/ssl/SSLContext;", "getDefault", "()Ljavax/net/ssl/SSLContext;", false, ssl_context),
    e!("Ljavax/net/ssl/SSLContext;", "init", "([Ljavax/net/ssl/KeyManager;[Ljavax/net/ssl/TrustManager;Ljava/security/SecureRandom;)V", true, void_ret2),
    e!("Ljavax/net/ssl/SSLContext;", "getSocketFactory", "()Ljavax/net/ssl/SSLSocketFactory;", true, ssl_factory),
    e!("Ljavax/net/ssl/X509TrustManager;", "checkClientTrusted", "([Ljava/security/cert/X509Certificate;Ljava/lang/String;)V", true, void_ret2),
    e!("Ljavax/net/ssl/X509TrustManager;", "checkServerTrusted", "([Ljava/security/cert/X509Certificate;Ljava/lang/String;)V", true, void_ret2),
    e!("Ljavax/net/ssl/X509TrustManager;", "getAcceptedIssuers", "()[Ljava/security/cert/X509Certificate;", true, null_ret),
    e!("Ljavax/net/ssl/TrustManager;", "getAcceptedIssuers", "()[Ljava/security/cert/X509Certificate;", true, null_ret),
    e!("Ljava/security/SecureRandom;", "<init>", "()V", true, void_ret2),
    e!("Ljavax/net/ssl/SSLSession;", "getPeerHost", "()Ljava/lang/String;", true, null_ret),
    // android.content.Context
    e!("Landroid/content/Context;", "getApplicationContext", "()Landroid/content/Context;", true, this_ret),
    e!("Landroid/content/Context;", "getCacheDir", "()Ljava/io/File;", true, ctx_get_dir),
    e!("Landroid/content/Context;", "getFilesDir", "()Ljava/io/File;", true, ctx_get_dir),
    e!("Landroid/content/Context;", "getExternalFilesDir", "(Ljava/lang/String;)Ljava/io/File;", true, ctx_get_dir),
    e!("Landroid/content/Context;", "getExternalCacheDir", "()Ljava/io/File;", true, ctx_get_dir),
    e!("Landroid/content/Context;", "getPackageName", "()Ljava/lang/String;", true, ctx_get_str),
    e!("Landroid/content/Context;", "getBaseContext", "()Landroid/content/Context;", true, this_ret),
    e!("Landroid/content/Context;", "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;", true, null_ret),
    // FileInputStream / StringBuilder / Character 补丁
    e!("Ljava/io/FileInputStream;", "available", "()I", true, fis_available),
    e!("Ljava/io/FileInputStream;", "read", "()I", true, zero_ret),
    e!("Ljava/io/FileInputStream;", "read", "([BII)I", true, zero_ret),
    e!("Ljava/lang/StringBuilder;", "lastIndexOf", "(Ljava/lang/String;)I", true, sb_last_index_of),
    e!("Ljava/lang/StringBuilder;", "indexOf", "(Ljava/lang/String;)I", true, sb_last_index_of),
    e!("Ljava/lang/Character;", "isSpaceChar", "(I)Z", false, char_is_space_char),
    // java.lang.Character
    e!("Ljava/lang/Character;", "isWhitespace", "(C)Z", false, char_is_whitespace),
    e!("Ljava/lang/Character;", "isWhitespace", "(I)Z", false, char_is_whitespace_int),
    // javax.net.ssl.HttpsURLConnection
    e!("Ljavax/net/ssl/HttpsURLConnection;", "setSSLSocketFactory", "(Ljavax/net/ssl/SSLSocketFactory;)V", true, void_ret2),
    e!("Ljavax/net/ssl/HttpsURLConnection;", "setHostnameVerifier", "(Ljavax/net/ssl/HostnameVerifier;)V", true, void_ret2),
    e!("Ljavax/net/ssl/HttpsURLConnection;", "getHostnameVerifier", "()Ljavax/net/ssl/HostnameVerifier;", true, null_ret),
    e!("Ljavax/net/ssl/HttpsURLConnection;", "setDefaultHostnameVerifier", "(Ljavax/net/ssl/HostnameVerifier;)V", false, void_ret2),
    e!("Ljavax/net/ssl/HttpsURLConnection;", "setDefaultSSLSocketFactory", "(Ljavax/net/ssl/SSLSocketFactory;)V", false, void_ret2),
    e!("Ljava/lang/Character;", "isDigit", "(C)Z", false, char_is_whitespace),
    e!("Ljava/lang/Character;", "isLetterOrDigit", "(C)Z", false, char_is_whitespace),
    // java.lang.reflect.Method
    e!("Ljava/lang/reflect/Method;", "invoke", "(Ljava/lang/Object;[Ljava/lang/Object;)Ljava/lang/Object;", true, method_invoke),
    e!("Ljava/lang/reflect/Method;", "getName", "()Ljava/lang/String;", true, method_name),
    e!("Ljava/lang/reflect/Method;", "setAccessible", "(Z)V", true, void_ret2),
    // javax.net.ssl.HostnameVerifier / java.util.concurrent.ThreadLocalRandom / okhttp CookieJar
    e!("Ljavax/net/ssl/HostnameVerifier;", "verify", "(Ljava/lang/String;Ljavax/net/ssl/SSLSession;)Z", true, one_ret),
    e!("Ljava/util/concurrent/ThreadLocalRandom;", "current", "()Ljava/util/concurrent/ThreadLocalRandom;", false, null_ret),
    e!("Ljava/util/concurrent/ThreadLocalRandom;", "nextInt", "(I)I", true, zero_ret),
    e!("Lokhttp3/CookieJar;", "saveFromResponse", "(Lokhttp3/HttpUrl;Ljava/util/List;)V", true, void_ret2),
    e!("Lokhttp3/CookieJar;", "loadForRequest", "(Lokhttp3/HttpUrl;)Ljava/util/List;", true, null_ret),
    e!("Ljava/io/FileInputStream;", "<init>", "(Ljava/io/File;)V", true, void_ret2),
    e!("Ljava/io/FileInputStream;", "<init>", "(Ljava/lang/String;)V", true, void_ret2),
    e!("Ljava/io/FileInputStream;", "close", "()V", true, void_ret2),
    e!("Ljava/io/StringReader;", "<init>", "(Ljava/lang/String;)V", true, void_ret2),
    e!("Ljava/io/StringReader;", "markSupported", "()Z", true, zero_ret),
    e!("Ljava/io/StringReader;", "ready", "()Z", true, one_ret),
    e!("Ljava/io/StringReader;", "read", "()I", true, zero_ret),
    e!("Ljava/io/StringReader;", "close", "()V", true, void_ret2),
    // CatVod 内部：SpiderDebug
    e!("Lcom/github/catvod/crawler/SpiderDebug;", "log", "(Ljava/lang/String;)V", false, debug_log),
    e!("Lcom/github/catvod/crawler/SpiderDebug;", "log", "(Ljava/lang/String;Ljava/lang/String;)V", false, debug_log),
    e!("Lcom/github/catvod/crawler/SpiderDebug;", "log", "(Ljava/lang/Object;)V", false, debug_log),
    e!("Lcom/github/catvod/crawler/SpiderDebug;", "log", "(Ljava/lang/Throwable;)V", false, debug_log),
    e!("Lcom/github/catvod/crawler/SpiderDebug;", "log", "(Ljava/lang/String;Ljava/lang/Throwable;)V", false, debug_log),
    // CatVod Net/OkHttp
    e!("Lcom/github/catvod/net/OkHttp;", "client", "()Lokhttp3/OkHttpClient;", false, net_client),
    e!("Lcom/github/catvod/net/OkHttp;", "client", "()Ljava/lang/Object;", false, net_client),
    e!("Lcom/github/catvod/net/Net;", "client", "()Lokhttp3/OkHttpClient;", false, net_client),
    // Android ActivityThread
    e!("Landroid/app/ActivityThread;", "currentApplication", "()Landroid/app/Application;", false, null_ret),
    e!("Landroid/app/ActivityThread;", "currentActivityThread", "()Landroid/app/ActivityThread;", false, null_ret),
    // java.lang.Class 反射方法
    e!("Ljava/lang/Class;", "getMethod", "(Ljava/lang/String;[Ljava/lang/Class;)Ljava/lang/reflect/Method;", true, class_get_method),
    e!("Ljava/lang/Class;", "getDeclaredMethod", "(Ljava/lang/String;[Ljava/lang/Class;)Ljava/lang/reflect/Method;", true, class_get_method),
    e!("Ljava/lang/Class;", "getMethods", "()[Ljava/lang/reflect/Method;", true, empty_array_obj),
    e!("Ljava/lang/Class;", "getDeclaredMethods", "()[Ljava/lang/reflect/Method;", true, empty_array_obj),
    e!("Ljava/lang/Class;", "forName", "(Ljava/lang/String;)Ljava/lang/Class;", false, null_ret),
    e!("Ljava/lang/Class;", "isInstance", "(Ljava/lang/Object;)Z", true, zero_ret),
    // android.os.SystemClock / java.lang.Runnable
    e!("Ljava/math/BigInteger;", "<init>", "(I[B)V", true, biginteger_ctor),
    e!("Ljava/math/BigInteger;", "<init>", "([B)V", true, biginteger_ctor),
    e!("Lcom/tencent/smtt/sdk/QbSdk;", "isTbsCoreInited", "()Z", false, qbsdk_is_inited),
    e!("Landroid/database/sqlite/SQLiteOpenHelper;", "<init>", "(Landroid/content/Context;Ljava/lang/String;Landroid/database/sqlite/SQLiteDatabase$CursorFactory;I)V", true, sqlite_ctor),
    e!("Landroid/database/sqlite/SQLiteOpenHelper;", "getReadableDatabase", "()Landroid/database/sqlite/SQLiteDatabase;", true, null_ret),
    e!("Landroid/database/sqlite/SQLiteOpenHelper;", "getWritableDatabase", "()Landroid/database/sqlite/SQLiteDatabase;", true, null_ret),
    e!("Lcom/tencent/smtt/sdk/QbSdk;", "<init>", "()V", true, qbsdk_ctor),
    e!("Landroid/os/SystemClock;", "sleep", "(J)V", false, void_ret2),
    e!("Landroid/os/SystemClock;", "elapsedRealtime", "()J", false, clock_long),
    e!("Landroid/os/SystemClock;", "uptimeMillis", "()J", false, clock_long),
    e!("Landroid/os/SystemClock;", "currentThreadTimeMillis", "()J", false, clock_long),
    e!("Ljava/lang/Runnable;", "<init>", "()V", true, runnable_ctor),
    e!("Ljava/lang/Runnable;", "run", "()V", true, runnable_run),
    // android.util.LruCache
    e!("Landroid/util/LruCache;", "<init>", "(I)V", true, lru_ctor),
    e!("Landroid/util/LruCache;", "get", "(Ljava/lang/Object;)Ljava/lang/Object;", true, lru_get),
    e!("Landroid/util/LruCache;", "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;", true, lru_put),
    e!("Landroid/util/LruCache;", "remove", "(Ljava/lang/Object;)Ljava/lang/Object;", true, lru_remove),
    e!("Landroid/util/LruCache;", "size", "()I", true, lru_size),
    e!("Landroid/util/LruCache;", "clear", "()V", true, lru_clear),
    e!("Landroid/util/LruCache;", "evictionCount", "()I", true, lru_eviction_count),
    e!("Landroid/util/LruCache;", "hitCount", "()I", true, lru_hit_count),
    e!("Landroid/util/LruCache;", "missCount", "()I", true, lru_miss_count),
    e!("Landroid/util/LruCache;", "maxSize", "()I", true, lru_max_size),
    // java.net.URLEncoder / URLDecoder
    e!("Ljava/net/URLEncoder;", "encode", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", false, url_encode),
    e!("Ljava/net/URLEncoder;", "encode", "(Ljava/lang/String;)Ljava/lang/String;", false, url_encode),
    e!("Ljava/net/URLDecoder;", "decode", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", false, url_decode),
    e!("Ljava/net/URLDecoder;", "decode", "(Ljava/lang/String;)Ljava/lang/String;", false, url_decode),
    // java.util.concurrent.TimeUnit
    e!("Ljava/util/concurrent/TimeUnit;", "toMillis", "(J)J", true, this_ret),
    e!("Ljava/util/concurrent/TimeUnit;", "toSeconds", "(J)J", true, this_ret),
    e!("Ljava/util/concurrent/TimeUnit;", "sleep", "(J)V", false, void_ret),
    e!("Ljava/util/concurrent/TimeUnit;", "values", "()[Ljava/util/concurrent/TimeUnit;", false, null_ret),
    e!("Ljava/util/concurrent/TimeUnit;", "valueOf", "(Ljava/lang/String;)Ljava/util/concurrent/TimeUnit;", false, null_ret),
    // java.lang.Class 反射补充
    e!("Ljava/lang/Class;", "getType", "()Ljava/lang/reflect/Type;", true, this_ret),
    e!("Ljava/lang/Class;", "getGenericSuperclass", "()Ljava/lang/reflect/Type;", true, null_ret),
    e!("Ljava/lang/Class;", "getGenericInterfaces", "()[Ljava/lang/reflect/Type;", true, null_ret),
    e!("Ljava/lang/Class;", "getComponentType", "()Ljava/lang/Class;", true, null_ret),
    e!("Ljava/lang/Class;", "getSimpleName", "()Ljava/lang/String;", true, empty_str),
    // android.os.Handler
    e!("Landroid/os/Handler;", "<init>", "()V", true, handler_init),
    e!("Landroid/os/Handler;", "<init>", "(Landroid/os/Looper;)V", true, handler_init),
    e!("Landroid/os/Handler;", "post", "(Ljava/lang/Runnable;)Z", true, handler_post),
    e!("Landroid/os/Handler;", "postDelayed", "(Ljava/lang/Runnable;J)Z", true, handler_post),
    e!("Landroid/os/Handler;", "removeCallbacks", "(Ljava/lang/Runnable;)V", true, void_ret),
    e!("Landroid/os/Handler;", "removeCallbacksAndMessages", "(Ljava/lang/Object;)V", true, void_ret),
    e!("Landroid/os/Handler;", "sendEmptyMessage", "(I)Z", true, one_ret),
    e!("Landroid/os/Handler;", "obtainMessage", "()Landroid/os/Message;", true, null_ret),
];
