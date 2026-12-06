use dexvm::dex::DexFile;
use std::collections::BTreeSet;

fn main() {
    let data = std::fs::read(std::env::args().nth(1).unwrap()).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let defined: BTreeSet<String> = dex.classes.iter()
        .map(|c| dex.type_descriptor(c.class_idx).to_string()).collect();
    let mut refs: BTreeSet<String> = BTreeSet::new();
    for s in &dex.strings {
        let x = s.as_ref();
        if x.starts_with('L') && x.ends_with(';') && x.contains('/') && !x.contains("$$") {
            refs.insert(x.to_string());
        }
    }
    let missing: Vec<_> = refs.difference(&defined).cloned().collect();
    println!("external classes: {}", missing.len());
    for x in &missing { println!("  {}", x); }
}
