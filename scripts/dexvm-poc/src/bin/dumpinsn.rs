//! 打印指定类/方法的可读字节码（解析类型名、方法名、字符串常量）
use dexvm::dex::{insn::decode_all, insn::Insn, DexFile};

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let data = std::fs::read(&a[1]).unwrap();
    let dex = DexFile::parse(&data).unwrap();
    let want_cls = &a[2];
    let want_m = a.get(3);

    let tname = |idx: u32| -> String {
        if (idx as usize) < dex.types.len() {
            dex.type_descriptor(idx).to_string()
        } else {
            format!("?type{}", idx)
        }
    };
    let mname = |idx: u32| -> String {
        match dex.method_key(idx) {
            Some((c, p, n)) => format!("{}.{}{}", tname(c),
                dex.strings[n as usize], dex.strings[p as usize]),
            None => format!("?m{}", idx),
        }
    };

    for cd in &dex.classes {
        let desc = dex.type_descriptor(cd.class_idx).to_string();
        if &desc != want_cls { continue; }
        let Some(d) = &cd.class_data else { continue };
        for m in d.direct_methods.iter().chain(d.virtual_methods.iter()) {
            let (_, pr, nm) = dex.method_key(m.method_idx).unwrap();
            let name = dex.strings[nm as usize].to_string();
            if let Some(w) = want_m { if &name != w { continue; } }
            let proto = &dex.protos[pr as usize];
            let params: Vec<String> = proto.params.iter().map(|t| tname(*t)).collect();
            println!("\n=== {}.{}({}){} ===", desc, name, params.join(","), tname(proto.return_type));
            let Some(code) = m.code.as_ref() else { println!("<no code>"); continue };
            let Ok(dec) = decode_all(&code.insns) else { println!("<decode fail>"); continue };
            for (i, ins) in dec.insns.iter().enumerate() {
                let s = match ins {
                    Insn::NewInstance(r, t) => format!("new-instance v{} {}", r, tname(*t)),
                    Insn::ConstString(r, s) => {
                        let txt: String = dex.strings[*s as usize].chars().take(50).collect();
                        format!("const-string v{} {:?}", r, txt)
                    }
                    Insn::Invoke(kind, mi, _) => format!("invoke-{:?} {}", kind, mname(*mi)),
                    Insn::SGetObj(r, f) | Insn::SGet(r, f) => format!("sget v{} f{}", r, f),
                    Insn::Const4(a, b) => format!("const/4 v{} #{}", a, b),
                    Insn::Const16(a, b) => format!("const/16 v{} #{}", a, b),
                    Insn::Move(a, b) => format!("move v{} v{}", a, b),
                    Insn::MoveResult(a) => format!("move-result v{}", a),
                    Insn::If(k, a, b, t) => format!("if-{:?} v{} v{} -> {}", k, a, b, t),
                    Insn::IfZ(k, a, t) => format!("if-{:?}z v{} -> {}", k, a, t),
                    Insn::Goto(t) => format!("goto -> {}", t),
                    Insn::ReturnVoid => "return-void".to_string(),
                    Insn::Return(r) => format!("return v{}", r),
                    other => {
                        let d = format!("{:?}", other);
                        if d.len() > 60 { format!("{}…", &d[..60]) } else { d }
                    }
                };
                println!("  {:4} {}", i, s);
            }
        }
    }
}
