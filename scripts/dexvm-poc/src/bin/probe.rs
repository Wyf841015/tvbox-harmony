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
    for cls in ["Lcom/github/catvod/spider/Demo;", "Lcom/github/catvod/spider/AList;"] {
        match ctx.call(cls, "<init>", &[]) {
            Ok(v) => println!("{} init OK: {:?}", cls, v),
            Err(e) => println!("{} init ERR: {:?}", cls, e),
        }
    }
}
