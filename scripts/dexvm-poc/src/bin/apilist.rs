use dexvm::dex::DexFile;
use std::collections::BTreeSet;

fn main() {
    let data = std::fs::read(std::env::args().nth(1).unwrap()).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let defined: BTreeSet<String> = dex.classes.iter()
        .map(|c| dex.type_descriptor(c.class_idx).to_string()).collect();
    let mut out: Vec<String> = Vec::new();
    for m in &dex.methods {
        let cls = dex.type_descriptor(m.class).to_string();
        if defined.contains(&cls) { continue; }
        if cls.starts_with("Ljava/") || cls.starts_with("Landroid/") || cls.starts_with("Ljavax/")
            || cls.starts_with("Ldalvik/") { continue; }
        let name = dex.strings.get(m.name as usize).map(|s| s.to_string()).unwrap_or_default();
        let pr = &dex.protos[m.proto as usize];
        let params: Vec<String> = pr.params.iter().map(|t| dex.type_descriptor(*t).to_string()).collect();
        let ret = dex.type_descriptor(pr.return_type).to_string();
        out.push(format!("{}|{}|({}){}", cls, name, params.join(""), ret));
    }
    out.sort(); out.dedup();
    for x in &out { println!("{}", x); }
}
