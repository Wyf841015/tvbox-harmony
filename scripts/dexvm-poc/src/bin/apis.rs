use dexvm::dex::DexFile;
use std::collections::BTreeSet;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let data = std::fs::read(&a[1]).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let prefix = a.get(2).map(|s| s.as_str()).unwrap_or("Landroid/");
    let defined: BTreeSet<String> = dex.classes.iter()
        .map(|c| dex.type_descriptor(c.class_idx).to_string()).collect();
    let mut out: Vec<String> = Vec::new();
    for m in &dex.methods {
        let cls = dex.type_descriptor(m.class).to_string();
        if defined.contains(&cls) || !cls.starts_with(prefix) { continue; }
        let name = dex.strings.get(m.name as usize).map(|s| s.to_string()).unwrap_or_default();
        let pr = &dex.protos[m.proto as usize];
        let params: Vec<String> = pr.params.iter().map(|t| dex.type_descriptor(*t).to_string()).collect();
        let ret = dex.type_descriptor(pr.return_type).to_string();
        out.push(format!("{}|{}|({}){}", cls, name, params.join(""), ret));
    }
    out.sort(); out.dedup();
    for x in &out { println!("{}", x); }
}
