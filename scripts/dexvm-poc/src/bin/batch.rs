//! 批量测试多个 csp_ spider 类的 TVBox 协议方法
//!
//! 用法：batch <dex> <classlist.txt>
//! classlist.txt 每行一个简单类名（如 Demo / XBPQ），会拼成
//! Lcom/github/catvod/spider/<name>;
//! 输出 CSV：类名,init,home,category,search,detail（值为 chars 数或 ERR:xxx）
#[path = "../okhttp_shims.rs"]
mod okhttp_shims;
#[path = "../jdk_shims.rs"]
mod jdk_shims;
#[path = "../android_shims.rs"]
mod android_shims;
#[path = "../catvod_shims.rs"]
mod catvod_shims;
#[path = "../dex_annots.rs"]
mod dex_annots;
#[path = "../gson_shims.rs"]
mod gson_shims;
#[path = "../net_shims.rs"]
mod net_shims;

use dexvm::vm::object::Native;
use dexvm::vm::value::JValue;
use dexvm::vm::error::JvmError;
use dexvm::{Context, SandboxOptions};

fn read_str(ctx: &mut Context, v: JValue) -> String {
    match v {
        JValue::Obj(id) => match ctx.vm().arena.objects.get(id as usize).and_then(|o| o.native.as_ref()) {
            Some(Native::Str(s)) => s.clone(),
            Some(Native::StringBuilder(s)) => s.clone(),
            _ => String::new(),
        },
        _ => String::new(),
    }
}

fn new_inst(ctx: &mut Context, desc: &str) -> JValue {
    match ctx.vm().ensure_class_by_desc(desc) {
        Ok(cid) => match ctx.vm().alloc_instance(cid) {
            Ok(oid) => {
                if let Some(o) = ctx.vm().arena.objects.get_mut(oid as usize) {
                    o.native = Some(if desc.contains("Map") {
                        Native::Map(Vec::new())
                    } else {
                        Native::List(Vec::new())
                    });
                }
                JValue::Obj(oid)
            }
            Err(_) => JValue::Null,
        },
        Err(_) => JValue::Null,
    }
}

/// 取异常消息
fn err_msg(ctx: &mut Context, e: &JvmError) -> String {
    match e {
        JvmError::Uncaught(id) => {
            let vm = ctx.vm();
            let obj = vm.arena.objects.get(*id as usize);
            // 异常类名（Throwable native 只有 message/cause，类名在对象所属 class 上）
            let cname = obj.and_then(|o| vm.classes.get(o.class as usize))
                .map(|c| vm.str_of(c.descriptor).to_string())
                .unwrap_or_else(|| "?".into());
            let short_name = cname.rsplit('/').next().unwrap_or(&cname)
                .trim_end_matches(';').to_string();
            let m = obj.and_then(|o| o.native.as_ref());
            match m {
                Some(Native::Throwable { message, .. }) => match message {
                    Some(s) if !s.is_empty() => format!("Uncaught:{}:{}", short_name, s),
                    _ => format!("Uncaught:{}", short_name),
                },
                _ => format!("Uncaught:{}", short_name),
            }
        }
        other => {
            let s = format!("{:?}", other);
            s.chars().take(170).collect()
        }
    }
}

fn first_type_id(json: &str) -> Option<String> {
    let key = "\"type_id\":\"";
    let i = json.find(key)? + key.len();
    let rest = &json[i..];
    let j = rest.find('"')?;
    Some(rest[..j].to_string())
}

/// 调一个方法，返回 "N chars" 或 "ERR:摘要"
fn call_method(
    ctx: &mut Context,
    oid: u32,
    name: &str,
    sig: &str,
    args: &[JValue],
) -> (bool, String, String) {
    match ctx.invoke_on(oid, name, sig, args) {
        Ok(v) => {
            let s = read_str(ctx, v);
            let n = s.chars().count();
            (true, format!("{}", n), s)
        }
        Err(e) => {
            let msg = err_msg(ctx, &e);
            let short: String = msg.chars().take(200).collect();
            (false, format!("ERR:{}", short.replace(',', ";")), String::new())
        }
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let dex_path = a.get(1).map(|s| s.as_str()).unwrap_or("fixtures/classes.dex");
    let list_path = a.get(2).cloned().unwrap_or_else(|| "/tmp/tvsrc/classlist.txt".into());

    let names: Vec<String> = std::fs::read_to_string(&list_path)
        .unwrap_or_default()
        .lines()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    eprintln!("[batch] {} 个类", names.len());
    // 真实 TVBox 站点配置里的 ext —— spider 的 init 用它取 token/json 等键
    let mut real_ext: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    if let Ok(tsv) = std::fs::read_to_string("/tmp/tvsrc/extends.tsv") {
        for line in tsv.lines() {
            if let Some((k, v)) = line.split_once('\t') {
                real_ext.insert(k.to_string(), v.to_string());
            }
        }
    }
    eprintln!("[batch] 真实 ext 配置 {} 条", real_ext.len());

    let data = std::fs::read(dex_path).expect("read dex");
    if let Ok(df) = dexvm::dex::DexFile::parse(&data) {
        dex_annots::install(dex_annots::parse(&df));
    }

    println!("class,init,home,category,search,detail");
    for name in &names {
        let cls = format!("Lcom/github/catvod/spider/{};", name);
        // 每个类独立 Context，避免 static 状态互相污染
        let mut ctx = match Context::new_with(&data, SandboxOptions::allow_all()) {
            Ok(c) => c,
            Err(_) => { println!("{},ERR:ctx,ERR,ERR,ERR,ERR", name); continue; }
        };
        if ctx.register_natives(&[
            android_shims::ANDROID_SHIMS,
            catvod_shims::CATVOD_SHIMS,
            gson_shims::JSON_SHIMS,
            net_shims::NET_SHIMS,
            jdk_shims::JDK_SHIMS,
            okhttp_shims::OKHTTP_SHIMS,
        ]).is_err() {
            println!("{},ERR:shims,ERR,ERR,ERR,ERR", name);
            continue;
        }
        jdk_shims::preload_classes(ctx.vm());
        gson_shims::setup_inheritance(ctx.vm());

        let cid = match ctx.vm().ensure_class_by_desc(&cls) {
            Ok(c) => c,
            Err(_) => { println!("{},ERR:noclass,ERR,ERR,ERR,ERR", name); continue; }
        };
        let oid = match ctx.vm().alloc_instance(cid) {
            Ok(o) => o,
            Err(_) => { println!("{},ERR:noalloc,ERR,ERR,ERR,ERR", name); continue; }
        };
        let (init_ok, init_v, _) = call_method(&mut ctx, oid, "<init>", "()V", &[]);
        if !init_ok {
            println!("{},{},ERR,ERR,ERR,ERR", name, init_v);
            continue;
        }

        // init(Context, extend) —— extend 格式因 spider 而异，失败则回退
        let mut init2 = String::new();
        // 真实 App 会传 Context；传 Null 会让 spider 取 cacheDir 时 NPE
        let fake_ctx = new_inst(&mut ctx, "Landroid/content/Context;");
        let mut ext_cands: Vec<String> = Vec::new();
        if let Some(e) = real_ext.get(name) { ext_cands.push(e.clone()); }
        ext_cands.push("{}".into());
        ext_cands.push("[]".into());
        ext_cands.push(String::new());
        for ext_s in &ext_cands {
            let ext = ctx.vm().alloc_string(ext_s);
            let (ok, v, _) = call_method(
                &mut ctx, oid, "init",
                "(Landroid/content/Context;Ljava/lang/String;)V",
                &[fake_ctx, ext],
            );
            init2 = v;
            if ok { break; }
        }

        // homeContent(boolean)
        let (h_ok, h_v, h_body) = call_method(
            &mut ctx, oid, "homeContent", "(Z)Ljava/lang/String;", &[JValue::Int(1)],
        );

        // categoryContent(String tid, String pg, Z, HashMap)
        let tid = first_type_id(&h_body).unwrap_or_else(|| "1".to_string());
        let tid_v = ctx.vm().alloc_string(&tid);
        let pg = ctx.vm().alloc_string("1");
        let map = new_inst(&mut ctx, "Ljava/util/HashMap;");
        let (c_ok, c_v, _) = call_method(
            &mut ctx, oid, "categoryContent",
            "(Ljava/lang/String;Ljava/lang/String;ZLjava/util/HashMap;)Ljava/lang/String;",
            &[tid_v, pg, JValue::Int(1), map],
        );

        // searchContent(String, Z)
        let key = ctx.vm().alloc_string("电影");
        let (s_ok, s_v, _) = call_method(
            &mut ctx, oid, "searchContent", "(Ljava/lang/String;Z)Ljava/lang/String;",
            &[key, JValue::Int(0)],
        );

        // detailContent(List) —— 真实调用会传带 URL 的列表；空列表会让 spider 的
        // list.get(0) 抛 IndexOutOfBounds，那是测试构造问题不是解析问题
        let list = new_inst(&mut ctx, "Ljava/util/ArrayList;");
        let fake_url = ctx.vm().alloc_string("https://example.com/vod/1.html");
        if let JValue::Obj(oid) = list {
            let _ = call_method(&mut ctx, oid, "add", "(Ljava/lang/Object;)Z", &[fake_url]);
        }
        let (d_ok, d_v, _) = call_method(
            &mut ctx, oid, "detailContent", "(Ljava/util/List;)Ljava/lang/String;",
            &[list],
        );

        eprintln!("[batch] {} done", name);
        println!("{},{},{},{},{},{}",
            name,
            if init2.starts_with("ERR") { init2.clone() } else { "ok".into() },
            h_v, c_v, s_v, d_v);
    }
}
