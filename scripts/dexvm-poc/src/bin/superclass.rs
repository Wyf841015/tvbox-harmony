use dexvm::dex::DexFile;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let data = std::fs::read(&a[1]).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let want = a.get(2).cloned().unwrap_or_default();
    for c in &dex.classes {
        let d = dex.type_descriptor(c.class_idx).to_string();
        if !d.contains(&want) { continue; }
        let sup = dex.type_descriptor(c.superclass_idx).to_string();
        let ifaces: Vec<String> = c.interfaces.iter()
            .map(|&i| dex.type_descriptor(i).to_string())
            .collect();
        println!("{:<46} extends {:<38} ifaces={:?}", d, sup, ifaces);
    }
}
