//! dexvm OHOS bridge —— 最小 C ABI，验证 dexvm 能否编成鸿蒙 .so
use dexvm::{Context, SandboxOptions};
use std::os::raw::{c_char, c_int};

static mut CTX: Option<Context> = None;

#[no_mangle]
pub extern "C" fn dexvm_version() -> *const c_char {
    b"dexvm-0.2.1\0".as_ptr() as *const c_char
}

/// 载入 DEX bytes，成功返回 0，失败返回 -1
#[no_mangle]
#[allow(static_mut_refs)]
pub unsafe extern "C" fn dexvm_load(ptr: *const u8, len: usize) -> c_int {
    if ptr.is_null() || len == 0 { return -1; }
    let data = std::slice::from_raw_parts(ptr, len);
    match Context::new_with(data, SandboxOptions::allow_all()) {
        Ok(ctx) => { CTX = Some(ctx); 0 }
        Err(_) => -1,
    }
}

#[no_mangle]
#[allow(static_mut_refs)]
pub unsafe extern "C" fn dexvm_loaded() -> c_int {
    if CTX.is_some() { 1 } else { 0 }
}
