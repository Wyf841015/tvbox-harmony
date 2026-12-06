#[path = "../android_shims.rs"]
mod android_shims;
#[path = "../catvod_shims.rs"]
mod catvod_shims;
#[path = "../gson_shims.rs"]
mod gson_shims;
#[path = "../net_shims.rs"]
mod net_shims;
#[path = "../dex_annots.rs"]
mod dex_annots;

use dexvm::vm::value::JValue;
use dexvm::{Context, SandboxOptions};

fn main() {
    let data = std::fs::read("fixtures/classes.dex").expect("read dex");
    if let Ok(df) = dexvm::dex::DexFile::parse(&data) {
        let m = dex_annots::parse(&df);
        println!("@SerializedName 注解: {} 条", m.len());
        dex_annots::install(m);
    }
    let mut ctx = Context::new_with(&data, SandboxOptions::allow_all()).expect("ctx");
    ctx.register_natives(&[android_shims::ANDROID_SHIMS,
        android_shims::ANDROID_SHIMS, catvod_shims::CATVOD_SHIMS, gson_shims::JSON_SHIMS, net_shims::NET_SHIMS])
        .expect("shims");
    gson_shims::setup_inheritance(ctx.vm());

    let cls = std::env::args().nth(1).map(|s| s.to_string())
        .unwrap_or_else(|| "Lcom/github/catvod/spider/Demo;".to_string());
    let cls: &str = &cls;
    let cid = match ctx.vm().ensure_class_by_desc(cls) {
        Ok(c) => c,
        Err(e) => { println!("class err: {:?}", e); return; }
    };
    let oid = match ctx.vm().alloc_instance(cid) {
        Ok(o) => o,
        Err(e) => { println!("alloc err: {:?}", e); return; }
    };
    let this = JValue::Obj(oid);

    match ctx.call(cls, "<init>", &[this]) {
        Ok(_) => println!("<init> ok"),
        Err(e) => { println!("<init> err: {:?}", e); return; }
    }

    for (name, args) in [
        ("homeContent", vec![this, JValue::Int(1)]),
        ("homeVideoContent", vec![this]),
    ] {
        match ctx.call(cls, name, &args) {
            Ok(JValue::Obj(o)) => {
                let s = match ctx.vm().arena.objects.get(o as usize).and_then(|x| x.native.as_ref()) {
                    Some(dexvm::vm::object::Native::Str(s)) => s.clone(),
                    other => format!("{:?}", other.is_some()),
                };
                println!("{} -> {} bytes\n{}", name, s.len(),
                    if s.len() > 400 { format!("{}...", &s[..400]) } else { s });
            }
            Ok(v) => println!("{} -> {:?}", name, v),
            Err(e) => println!("{} ERR {:?}", name, e),
        }
    }
}
