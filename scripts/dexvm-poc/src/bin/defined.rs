use dexvm::dex::DexFile;
use std::collections::BTreeSet;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let data = std::fs::read(&a[1]).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let prefix = a.get(2).map(|s| s.as_str()).unwrap_or("");
    let mut out: BTreeSet<String> = BTreeSet::new();
    for c in &dex.classes {
        let d = dex.type_descriptor(c.class_idx).to_string();
        if d.starts_with(prefix) { out.insert(d); }
    }
    for x in &out { println!("{}", x); }
    eprintln!("total: {}", out.len());
}
