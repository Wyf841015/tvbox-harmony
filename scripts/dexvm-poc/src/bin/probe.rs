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
use dexvm::dex::DexFile;
use dexvm::{Context, SandboxOptions};

fn main() {
    let path = std::env::args().nth(1).expect("usage: probe <dex>");
    let data = std::fs::read(&path).expect("read");
    println!("bytes={}", data.len());

    let dex = DexFile::parse(&data).expect("parse dex");
    println!("classes={}", dex.classes.len());
    for cd in &dex.classes {
        let desc = dex.type_descriptor(cd.class_idx).to_string();
        if desc.contains("catvod/spider") && !desc.contains("/merge/") {
            if let Some(d) = &cd.class_data {
                let n = d.direct_methods.len() + d.virtual_methods.len();
                println!("  {} ({} methods)", desc, n);
            }
        }
    }

    let mut ctx = Context::new_with(&data, SandboxOptions::allow_all()).expect("Context");
    ctx.register_natives(&[android_shims::ANDROID_SHIMS,
        android_shims::ANDROID_SHIMS, catvod_shims::CATVOD_SHIMS, gson_shims::JSON_SHIMS, net_shims::NET_SHIMS]).expect("register shims");
    gson_shims::setup_inheritance(ctx.vm());
    println!("shims: catvod={} json={}", catvod_shims::CATVOD_SHIMS.len(), gson_shims::JSON_SHIMS.len());
    for cls in [
        "Lcom/github/catvod/spider/Demo;", "Lcom/github/catvod/spider/AList;",
        "Lcom/github/catvod/spider/WebDAV;", "Lcom/github/catvod/spider/Samba;",
        "Lcom/github/catvod/spider/Market;", "Lcom/github/catvod/spider/Local;",
        "Lcom/github/catvod/spider/MQiTV;", "Lcom/github/catvod/spider/Push;",
        "Lcom/github/catvod/spider/Proxy;", "Lcom/github/catvod/spider/a;",
        "Lcom/github/catvod/spider/b;", "Lcom/github/catvod/spider/c;",
        "Lcom/github/catvod/spider/d;", "Lcom/github/catvod/spider/e;",
        "Lcom/github/catvod/spider/f;",
    ] {
        match ctx.call(cls, "<init>", &[]) {
            Ok(_) => println!("  OK   {}", cls),
            Err(e) => println!("  FAIL {} -> {:?}", cls, e),
        }
    }
}
