use dexvm::{Context, SandboxOptions};
use dexvm::vm::value::JValue;
use dexvm::vm::object::Native;

fn jstr(ctx: &mut Context, v: &JValue) -> String {
    if let JValue::Obj(o) = v {
        match &ctx.vm().arena.objects[*o as usize].native {
            Some(Native::Str(s)) => s.clone(),
            _ => format!("{:?}", v),
        }
    } else { format!("{:?}", v) }
}

fn main() {
    let path = std::env::args().nth(1).expect("usage: dexvm-poc <dex>");
    let data = std::fs::read(&path).expect("read dex");
    let mut ctx = Context::new_with(&data, SandboxOptions::allow_all()).expect("load dex");
    let cls = "Lcom/wyf/test/Spider;";
    println!("DEX bytes: {}", data.len());

    let r = ctx.call(cls, "add", &[JValue::Int(2), JValue::Int(3)]).expect("call add");
    println!("add(2,3) = {:?}", r);

    let r = ctx.call(cls, "name", &[]).expect("call name");
    println!("name() = {}", jstr(&mut ctx, &r));

    let a = ctx.vm().alloc_string("hello");
    let b = ctx.vm().alloc_string("world");
    let r = ctx.call(cls, "concat", &[a, b]).expect("call concat");
    println!("concat(hello,world) = {}", jstr(&mut ctx, &r));
}
