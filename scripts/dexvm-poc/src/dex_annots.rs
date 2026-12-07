//! 解析 DEX 中 field 级 `@SerializedName` 注解
//!
//! dexvm 只解析了 class 级 Signature 注解，field 级需要自己走
//! annotations_directory_item → annotation_set_item → annotation_item。
//! 结果按 "类描述符#字段名" 存进全局表，供 gson 反射序列化时替换 key。
use dexvm::dex::DexFile;
use std::collections::HashMap;
use std::sync::RwLock;

static ANNOTS: RwLock<Option<HashMap<String, String>>> = RwLock::new(None);

fn u32at(d: &[u8], o: usize) -> u32 {
    if o + 4 > d.len() { return 0; }
    u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]])
}

fn uleb(d: &[u8], o: &mut usize) -> u32 {
    let mut r = 0u32;
    let mut s = 0u32;
    while *o < d.len() {
        let b = d[*o];
        *o += 1;
        r |= ((b & 0x7f) as u32) << s;
        if b & 0x80 == 0 { break; }
        s += 7;
        if s > 28 { break; }
    }
    r
}

/// 解一个 encoded_value；只对 VALUE_STRING 返回内容，其余正确跳过
fn enc_value(d: &[u8], o: &mut usize) -> Option<u32> {
    if *o >= d.len() { return None; }
    let h = d[*o];
    *o += 1;
    let vt = h & 0x1f;
    let arg = (h >> 5) as usize;
    match vt {
        0x00 => { *o += 1; None }                       // byte
        0x02 | 0x03 | 0x04 | 0x06 | 0x10 | 0x11 => { *o += arg + 1; None }
        0x15 | 0x16 => { uleb(d, o); None }
        0x17 => {                                        // string index
            let n = arg + 1;
            let mut v = 0u32;
            for i in 0..n { if *o + i < d.len() { v |= (d[*o + i] as u32) << (8 * i); } }
            *o += n;
            Some(v)
        }
        0x18 | 0x19 | 0x1a | 0x1b => { *o += arg + 1; None }
        0x1c => {                                        // array
            let n = uleb(d, o);
            for _ in 0..n { enc_value(d, o); }
            None
        }
        0x1d => {                                        // nested annotation
            uleb(d, o);
            let n = uleb(d, o);
            for _ in 0..n { uleb(d, o); enc_value(d, o); }
            None
        }
        0x1e | 0x1f => None,                             // null / boolean
        _ => None,
    }
}

/// 解析全部 field 注解，返回 "类#字段" -> 序列化名
pub fn parse(dex: &DexFile) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let d: &[u8] = &dex.data;

    // 找 @SerializedName 的 type 索引
    let sn_idx = dex.types.iter().position(|&t| {
        dex.strings.get(t as usize).map(|s| s.as_ref() == "Lcom/google/gson/annotations/SerializedName;")
            .unwrap_or(false)
    });
    let Some(sn_idx) = sn_idx else { return out };
    let sn_idx = sn_idx as u32;

    let class_defs_size = u32at(d, 0x60) as usize;
    let class_defs_off = u32at(d, 0x64) as usize;
    if class_defs_off == 0 || class_defs_off >= d.len() { return out; }

    for i in 0..class_defs_size {
        let base = class_defs_off + i * 32;
        if base + 32 > d.len() { break; }
        let class_idx = u32at(d, base);
        let annots_off = u32at(d, base + 20) as usize;
        if annots_off == 0 || annots_off >= d.len() { continue; }
        let class_desc = dex.type_descriptor(class_idx).to_string();

        // annotations_directory_item
        let fields_size = u32at(d, annots_off + 4) as usize;
        for j in 0..fields_size {
            let fa = annots_off + 16 + j * 8;
            if fa + 8 > d.len() { break; }
            let field_idx = u32at(d, fa) as usize;
            let set_off = u32at(d, fa + 4) as usize;
            if set_off == 0 || set_off >= d.len() { continue; }
            let Some(fld) = dex.fields.get(field_idx) else { continue };
            let fname = dex.strings.get(fld.name as usize).map(|s| s.to_string()).unwrap_or_default();

            // annotation_set_item
            let n = u32at(d, set_off) as usize;
            for k in 0..n {
                let p = set_off + 4 + k * 4;
                if p + 4 > d.len() { break; }
                let ann_off = u32at(d, p) as usize;
                if ann_off == 0 || ann_off >= d.len() { continue; }
                let mut o = ann_off + 1;                  // 跳过 visibility
                let type_idx = uleb(d, &mut o);
                let sz = uleb(d, &mut o);
                if type_idx != sn_idx { continue; }
                for _ in 0..sz {
                    let name_idx = uleb(d, &mut o);
                    let val = enc_value(d, &mut o);
                    let is_value = dex.strings.get(name_idx as usize)
                        .map(|s| s.as_ref() == "value").unwrap_or(false);
                    if is_value {
                        if let Some(si) = val {
                            if let Some(sv) = dex.strings.get(si as usize) {
                                out.insert(format!("{}#{}", class_desc, fname), sv.to_string());
                            }
                        }
                    }
                }
            }
        }
    }
    out
}

/// 装载全局表（每次 load 覆盖）
pub fn install(map: HashMap<String, String>) {
    if let Ok(mut g) = ANNOTS.write() { *g = Some(map); }
}

/// 查序列化名
pub fn serialized_name(class_desc: &str, field: &str) -> Option<String> {
    let g = ANNOTS.read().ok()?;
    let m = g.as_ref()?;
    m.get(&format!("{}#{}", class_desc, field)).cloned()
}

pub fn count() -> usize {
    ANNOTS.read().ok().and_then(|g| g.as_ref().map(|m| m.len())).unwrap_or(0)
}
