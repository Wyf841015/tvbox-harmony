//! 批量扫描：给一个 dex 和类名清单，统计各类 invoke 的目标
//! 用途：确认「全部 spider 类实际用到 jsoup 的哪些 API」，得出替换清单
use dexvm::dex::{insn::decode_all, insn::Insn, DexFile};
use std::collections::{HashMap, HashSet};

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let data = std::fs::read(&a[1]).unwrap();
    let dex = DexFile::parse(&data).unwrap();

    let want: HashSet<String> = match a.get(2) {
        Some(p) => std::fs::read_to_string(p)
            .unwrap()
            .lines()
            .map(|l| l.trim().to_string())
            .filter(|l| !l.is_empty())
            .collect(),
        None => HashSet::new(),
    };

    let tname = |idx: u32| -> String {
        if (idx as usize) < dex.types.len() {
            dex.type_descriptor(idx).to_string()
        } else {
            format!("?type{}", idx)
        }
    };

    // owner 类 -> 总调用次数
    let mut targets: HashMap<String, u64> = HashMap::new();
    // (owner, 方法名) -> 次数
    let mut methods: HashMap<String, u64> = HashMap::new();

    let mut scanned = 0usize;
    let mut missing: Vec<String> = Vec::new();
    let mut found: HashSet<String> = HashSet::new();

    for cd in &dex.classes {
        let desc = dex.type_descriptor(cd.class_idx).to_string();
        if !want.is_empty() && !want.contains(&desc) {
            continue;
        }
        scanned += 1;
        found.insert(desc.clone());
        let Some(d) = &cd.class_data else { continue };
        for m in d.direct_methods.iter().chain(d.virtual_methods.iter()) {
            let Some(code) = m.code.as_ref() else { continue };
            let Ok(dec) = decode_all(&code.insns) else { continue };
            for ins in dec.insns.iter() {
                if let Insn::Invoke(_kind, mi, _) = ins {
                    if let Some((c, _p, n)) = dex.method_key(*mi) {
                        let owner = tname(c);
                        *targets.entry(owner.clone()).or_insert(0) += 1;
                        *methods
                            .entry(format!("{}\t{}", owner, dex.strings[n as usize]))
                            .or_insert(0) += 1;
                    }
                }
            }
        }
    }

    for w in &want {
        if !found.contains(w) {
            missing.push(w.clone());
        }
    }

    eprintln!("扫描类数={} 命中={} 缺失={}", want.len(), found.len(), missing.len());
    for m in &missing {
        eprintln!("  缺失: {}", m);
    }

    println!("## 按类聚合（次数\\t目标类）");
    let mut v: Vec<_> = targets.into_iter().collect();
    v.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    for (k, n) in &v {
        println!("{}\t{}", n, k);
    }

    println!("\\n## 按方法聚合（次数\\t目标类\\t方法名）");
    let mut v2: Vec<_> = methods.into_iter().collect();
    v2.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    for (k, n) in &v2 {
        println!("{}\t{}", n, k);
    }
}
