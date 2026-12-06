//! 端到端：homeContent → categoryContent → searchContent → detailContent
//! 用 homeContent 返回的真实 type_id 驱动后续调用。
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
            _ => format!("<obj:{}>", id),
        },
        _ => format!("{:?}", v),
    }
}

/// 造一个空的 java 集合实例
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

/// 取异常消息（Uncaught 携带 Throwable 对象）
fn err_msg(ctx: &mut Context, e: &JvmError) -> String {
    match e {
        JvmError::Uncaught(id) => {
            let n = ctx.vm().arena.objects.get(*id as usize).and_then(|o| o.native.as_ref());
            match n {
                Some(Native::Throwable { message, .. }) => {
                    format!("Uncaught({}): {:?}", id, message)
                }
                Some(_) => format!("Uncaught({}): <non-throwable payload>", id),
                None => format!("Uncaught({}): <no payload>", id),
            }
        }
        other => format!("{:?}", other),
    }
}

/// 从 homeContent JSON 里抠第一个 type_id
fn first_type_id(json: &str) -> Option<String> {
    let key = "\"type_id\":\"";
    let i = json.find(key)? + key.len();
    let rest = &json[i..];
    let j = rest.find('"')?;
    Some(rest[..j].to_string())
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let dex_path = args.get(1).map(|s| s.as_str()).unwrap_or("fixtures/classes.dex");
    let cls = args.get(2).cloned().unwrap_or_else(|| "Lcom/github/catvod/spider/Demo;".to_string());

    let data = std::fs::read(dex_path).expect("read dex");
    if let Ok(df) = dexvm::dex::DexFile::parse(&data) {
        let m = dex_annots::parse(&df);
        eprintln!("[annots] {} 条 @SerializedName", m.len());
        dex_annots::install(m);
    }
    let mut ctx = Context::new_with(&data, SandboxOptions::allow_all()).expect("ctx");
    ctx.register_natives(&[
        android_shims::ANDROID_SHIMS,
        catvod_shims::CATVOD_SHIMS,
        gson_shims::JSON_SHIMS,
        net_shims::NET_SHIMS,
            jdk_shims::JDK_SHIMS,
            okhttp_shims::OKHTTP_SHIMS,
    ]).expect("shims");
    jdk_shims::preload_classes(ctx.vm());
        gson_shims::setup_inheritance(ctx.vm());

    // 用 invoke_on：它不跑 GC，参数对象不会在两次调用之间被回收
    // （Context::call 开头会 gc()，传对象参数时 oid 会被复用成别的类型）
    let cid = match ctx.vm().ensure_class_by_desc(&cls) {
        Ok(c) => c,
        Err(e) => { println!("class err: {:?}", e); return; }
    };
    let oid = match ctx.vm().alloc_instance(cid) {
        Ok(o) => o,
        Err(e) => { println!("alloc err: {:?}", e); return; }
    };
    if let Err(e) = ctx.invoke_on(oid, "<init>", "()V", &[]) {
        println!("<init> ERR {:?}", e);
        return;
    }
    println!("[{}] <init> ok", cls);

    // TVBox 生命周期：init(Context, extend)
    let ext = ctx.vm().alloc_string("");
    match ctx.invoke_on(oid, "init", "(Landroid/content/Context;Ljava/lang/String;)V", &[JValue::Null, ext]) {
        Ok(_) => println!("init ok"),
        Err(e) => { let m = err_msg(&mut ctx, &e); println!("init ERR {}", m); }
    }
    println!();

    // 1. homeContent
    let mut tid = String::new();
    match ctx.invoke_on(oid, "homeContent", "(Z)Ljava/lang/String;", &[JValue::Int(1)]) {
        Ok(v) => {
            let s = read_str(&mut ctx, v);
            println!("homeContent: {} chars", s.chars().count());
            println!("  {}{}", s.chars().take(200).collect::<String>(),
                if s.chars().count() > 200 { "…" } else { "" });
            tid = first_type_id(&s).unwrap_or_default();
            println!("  → 第一个 type_id = {:?}\n", tid);
        }
        Err(e) => { let m = err_msg(&mut ctx, &e); println!("homeContent ERR {}\n", m); }
    }

    // 2. categoryContent(tid, String, Z, HashMap)
    if !tid.is_empty() {
        let tid_v = ctx.vm().alloc_string(&tid);
        let pg = ctx.vm().alloc_string("1");
        let map = new_inst(&mut ctx, "Ljava/util/HashMap;");
        match ctx.invoke_on(oid, "categoryContent", "(Ljava/lang/String;Ljava/lang/String;ZLjava/util/HashMap;)Ljava/lang/String;", &[tid_v, pg, JValue::Int(1), map]) {
            Ok(v) => {
                let s = read_str(&mut ctx, v);
                println!("categoryContent({}): {} chars", tid, s.chars().count());
                println!("  {}{}\n", s.chars().take(240).collect::<String>(),
                    if s.chars().count() > 240 { "…" } else { "" });
            }
            Err(e) => { let m = err_msg(&mut ctx, &e); println!("categoryContent ERR {}\n", m); }
        }
    }

    // 3. searchContent(String, Z)
    let key = ctx.vm().alloc_string("测试");
    match ctx.invoke_on(oid, "searchContent", "(Ljava/lang/String;Z)Ljava/lang/String;", &[key, JValue::Int(0)]) {
        Ok(v) => {
            let s = read_str(&mut ctx, v);
            println!("searchContent: {} chars", s.chars().count());
            println!("  {}{}\n", s.chars().take(240).collect::<String>(),
                if s.chars().count() > 240 { "…" } else { "" });
        }
        Err(e) => { let m = err_msg(&mut ctx, &e); println!("searchContent ERR {}\n", m); }
    }

    // 4. detailContent(List)
    let list = new_inst(&mut ctx, "Ljava/util/ArrayList;");
    match ctx.invoke_on(oid, "detailContent", "(Ljava/util/List;)Ljava/lang/String;", &[list]) {
        Ok(v) => {
            let s = read_str(&mut ctx, v);
            println!("detailContent: {} chars", s.chars().count());
            println!("  {}{}", s.chars().take(240).collect::<String>(),
                if s.chars().count() > 240 { "…" } else { "" });
        }
        Err(e) => { let m = err_msg(&mut ctx, &e); println!("detailContent ERR {}", m); }
    }
}
