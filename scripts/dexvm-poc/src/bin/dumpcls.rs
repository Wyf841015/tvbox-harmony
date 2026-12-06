use dexvm::dex::{DexFile, insn::Insn};
use std::collections::BTreeSet;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let data = std::fs::read(&a[1]).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let want = &a[2]; // e.g. Lcom/github/catvod/spider/Demo;

    for cd in &dex.classes {
        let desc = dex.type_descriptor(cd.class_idx).to_string();
        if &desc != want { continue; }
        let Some(d) = &cd.class_data else { continue };
        println!("CLASS {}", desc);
        for m in d.direct_methods.iter().chain(d.virtual_methods.iter()) {
            let (_, pr, nm) = dex.method_key(m.method_idx).unwrap();
            let name = dex.strings[nm as usize].to_string();
            let proto = &dex.protos[pr as usize];
            let params: Vec<String> = proto.params.iter().map(|t| dex.type_descriptor(*t).to_string()).collect();
            let ret = dex.type_descriptor(proto.return_type).to_string();
            println!("\n  {}({}){}", name, params.join(""), ret);
            let Some(code) = m.code.as_ref() else { println!("    <no code>"); continue };
            let Ok(dec) = dexvm::dex::insn::decode_all(&code.insns) else { continue };
            let mut calls: BTreeSet<String> = BTreeSet::new();
            let mut strs: BTreeSet<String> = BTreeSet::new();
            for i in 0..dec.insns.len() {
                match &dec.insns[i] {
                    Insn::Invoke(_, mi, _) => {
                        if let Some((cl, p2, n2)) = dex.method_key(*mi) {
                            calls.insert(format!("{}.{}{}", dex.type_descriptor(cl),
                                dex.strings[n2 as usize], dex.strings[p2 as usize]));
                        }
                    }
                    Insn::ConstString(_, si) => { strs.insert(dex.strings[*si as usize].to_string()); }
                    _ => {}
                }
            }
            for c in calls { println!("    CALL {}", c); }
            for s in strs.iter().take(6) { println!("    STR  {:?}", s); }
        }
    }
}
