#[path = "../catvod_shims.rs"]
mod catvod_shims;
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
    ctx.register_natives(&[catvod_shims::CATVOD_SHIMS]).expect("register shims");
    println!("shims registered: {}", catvod_shims::CATVOD_SHIMS.len());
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
