//! 自动生成的 TVBox/CatVodSpider 宿主 API noop shim
//! 来源：custom_spider.jar 的 classes.dex method_ids（外部类引用）
//! gson / org.json 由 gson_shims.rs、Net 由 net_shims.rs 提供真实实现。
use dexvm::vm::object::Native;
use dexvm::vm::native::{NativeEntry, NatErr};
use dexvm::vm::value::JValue;
use dexvm::vm::Vm;

fn shim_void(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }
fn shim_int(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }
fn shim_str(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(vm.alloc_string("")) }
fn shim_obj(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }


// ---- Spider 基类协议方法默认实现（子类未 override 时走这里）----
fn sp_void(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Null) }
fn sp_empty_obj(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(vm.alloc_string("{}")) }
fn sp_home(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(vm.alloc_string("{\"class\":[],\"filters\":{}}"))
}
fn sp_category(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(vm.alloc_string("{\"list\":[],\"page\":1,\"pagecount\":1,\"limit\":20,\"total\":0}"))
}
fn sp_list(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(vm.alloc_string("{\"list\":[]}")) }
fn sp_player(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    Ok(vm.alloc_string("{\"parse\":0,\"url\":\"\"}"))
}
fn sp_false(_vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> { Ok(JValue::Int(0)) }

fn sp_safe_dns(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    match vm.ensure_class_by_desc("Lokhttp3/Dns;") {
        Ok(c) => match vm.alloc_instance(c) {
            Ok(id) => Ok(JValue::Obj(id)),
            Err(_) => Ok(JValue::Null),
        },
        Err(_) => Ok(JValue::Null),
    }
}

fn sp_get_activity(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    let o = match vm.ensure_class_by_desc("Landroid/content/Context;") {
        Ok(c) => match vm.alloc_instance(c) {
            Ok(id) => JValue::Obj(id),
            Err(_) => JValue::Null,
        },
        Err(_) => JValue::Null,
    };
    Ok(o)
}

fn sp_okhttp(vm: &mut Vm, _args: &[JValue]) -> Result<JValue, NatErr> {
    let o = match vm.ensure_class_by_desc("Lokhttp3/OkHttpClient;") {
        Ok(c) => match vm.alloc_instance(c) {
            Ok(id) => {
                if let Some(ob) = vm.arena.objects.get_mut(id as usize) {
                    ob.native = Some(Native::Map(Vec::new()));
                }
                JValue::Obj(id)
            }
            Err(_) => JValue::Null,
        },
        Err(_) => JValue::Null,
    };
    Ok(o)
}

pub static CATVOD_SHIMS: &[NativeEntry] = &[
    NativeEntry { class: "Landroidx/core/content/FileProvider;", name: "getUriForFile", sig: "(Landroid/content/Context;Ljava/lang/String;Ljava/io/File;)Landroid/net/Uri;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/fongmi/quickjs/JSObject;", name: "setProperty", sig: "(Ljava/lang/String;Lcom/fongmi/quickjs/JSCallFunction;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/fongmi/quickjs/QuickJSContext;", name: "getGlobalObject", sig: "()Lcom/fongmi/quickjs/JSObject;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime$Instance;", name: "call", sig: "(Ljava/lang/String;[Ljava/lang/Object;)[Ljava/lang/Object;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime$Instance;", name: "close", sig: "()V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime$Module;", name: "close", sig: "()V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime;", name: "<init>", sig: "()V", instance: true, f: shim_void },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime;", name: "close", sig: "()V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime;", name: "compile", sig: "([B)Lcom/fongmi/quickjs/WasmRuntime$Module;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/fongmi/quickjs/WasmRuntime;", name: "instantiate", sig: "(Lcom/fongmi/quickjs/WasmRuntime$Module;)Lcom/fongmi/quickjs/WasmRuntime$Instance;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/Runtime;", name: "context", sig: "()Landroid/content/Context;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/Runtime;", name: "toast", sig: "(Ljava/lang/String;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "<init>", sig: "()V", instance: true, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "init", sig: "(Landroid/content/Context;Ljava/lang/String;)V", instance: true, f: sp_void },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "homeContent", sig: "(Z)Ljava/lang/String;", instance: true, f: sp_home },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "homeVideoContent", sig: "()Ljava/lang/String;", instance: true, f: sp_list },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "categoryContent", sig: "(Ljava/lang/String;Ljava/lang/String;ZLjava/util/HashMap;)Ljava/lang/String;", instance: true, f: sp_category },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "searchContent", sig: "(Ljava/lang/String;Z)Ljava/lang/String;", instance: true, f: sp_list },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "detailContent", sig: "(Ljava/util/List;)Ljava/lang/String;", instance: true, f: sp_list },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "playerContent", sig: "(Ljava/lang/String;Ljava/lang/String;Ljava/util/List;)Ljava/lang/String;", instance: true, f: sp_player },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "action", sig: "(Ljava/lang/String;)Ljava/lang/String;", instance: true, f: sp_empty_obj },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "manualVideoCheck", sig: "()Z", instance: true, f: sp_false },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "isVideoFormat", sig: "(Ljava/lang/String;)Z", instance: true, f: sp_false },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "destroy", sig: "()V", instance: true, f: sp_void },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "getToken", sig: "()Ljava/lang/String;", instance: true, f: sp_empty_obj },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "safeDns", sig: "()Lokhttp3/Dns;", instance: true, f: sp_safe_dns },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "client", sig: "()Lokhttp3/OkHttpClient;", instance: true, f: sp_okhttp },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "client", sig: "()Ljava/lang/Object;", instance: true, f: sp_okhttp },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "danmakuUrl", sig: "(Ljava/lang/String;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "dialog", sig: "(Lorg/json/JSONObject;)Lorg/json/JSONObject;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "dialog", sig: "(Lorg/json/JSONObject;Lcom/github/catvod/utils/Dialog$Callback;)Lorg/json/JSONObject;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "getActivity", sig: "()Landroid/app/Activity;", instance: false, f: sp_get_activity },
    NativeEntry { class: "Lcom/github/catvod/crawler/Spider;", name: "proxyUrl", sig: "(Ljava/util/Map;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/net/Download;", name: "cancel", sig: "()Lcom/github/catvod/net/Download;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/net/Download;", name: "create", sig: "(Ljava/lang/String;Ljava/io/File;)Lcom/github/catvod/net/Download;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/net/Download;", name: "pause", sig: "()Lcom/github/catvod/net/Download;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/net/Download;", name: "start", sig: "(Lcom/github/catvod/net/Download$Callback;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/net/Net$StreamResult;", name: "close", sig: "()V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/net/NetOptions;", name: "from", sig: "(Ljava/lang/String;)Lcom/github/catvod/net/NetOptions;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/net/NetSocket;", name: "cancel", sig: "()V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/net/NetSocket;", name: "close", sig: "()V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/net/NetSocket;", name: "send", sig: "([B)Z", instance: false, f: shim_int },
    NativeEntry { class: "Lcom/github/catvod/utils/Crypto;", name: "aes", sig: "(Ljava/lang/String;ZLjava/lang/String;ZLjava/lang/String;Ljava/lang/String;Z)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/utils/Crypto;", name: "randomUrlSafe", sig: "(I)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/utils/Crypto;", name: "sha256", sig: "(Ljava/lang/String;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/utils/Js;", name: "eval", sig: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/utils/Json;", name: "link", sig: "(Ljava/lang/String;Lcom/google/gson/JsonObject;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/utils/Local;", name: "delete", sig: "(Ljava/lang/String;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/utils/Local;", name: "get", sig: "(Ljava/lang/String;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/github/catvod/utils/Local;", name: "set", sig: "(Ljava/lang/String;Ljava/lang/String;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/utils/Path;", name: "list", sig: "(Ljava/io/File;)Ljava/util/List;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/utils/Path;", name: "move", sig: "(Ljava/io/File;Ljava/io/File;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/github/catvod/utils/Task;", name: "submit", sig: "(Ljava/lang/Runnable;)Ljava/util/concurrent/Future;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/github/catvod/utils/UriUtil;", name: "resolve", sig: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/google/re2j/Matcher;", name: "find", sig: "()Z", instance: false, f: shim_int },
    NativeEntry { class: "Lcom/google/re2j/Pattern;", name: "compile", sig: "(Ljava/lang/String;)Lcom/google/re2j/Pattern;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/google/re2j/Pattern;", name: "matcher", sig: "(Ljava/lang/CharSequence;)Lcom/google/re2j/Matcher;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/google/re2j/Pattern;", name: "toString", sig: "()Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/hierynomus/msfscc/fileinformation/FileIdBothDirectoryInformation;", name: "getFileAttributes", sig: "()J", instance: false, f: shim_int },
    NativeEntry { class: "Lcom/hierynomus/msfscc/fileinformation/FileIdBothDirectoryInformation;", name: "getFileName", sig: "()Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/hierynomus/protocol/commons/EnumWithValue$EnumUtils;", name: "isSet", sig: "(JLcom/hierynomus/protocol/commons/EnumWithValue;)Z", instance: false, f: shim_int },
    NativeEntry { class: "Lcom/hierynomus/protocol/commons/IOUtils;", name: "closeQuietly", sig: "([Ljava/lang/AutoCloseable;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lcom/hierynomus/smbj/SMBClient;", name: "<init>", sig: "()V", instance: true, f: shim_void },
    NativeEntry { class: "Lcom/hierynomus/smbj/SMBClient;", name: "connect", sig: "(Ljava/lang/String;I)Lcom/hierynomus/smbj/connection/Connection;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/hierynomus/smbj/auth/AuthenticationContext;", name: "<init>", sig: "(Ljava/lang/String;[CLjava/lang/String;)V", instance: true, f: shim_void },
    NativeEntry { class: "Lcom/hierynomus/smbj/auth/AuthenticationContext;", name: "guest", sig: "()Lcom/hierynomus/smbj/auth/AuthenticationContext;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/hierynomus/smbj/connection/Connection;", name: "authenticate", sig: "(Lcom/hierynomus/smbj/auth/AuthenticationContext;)Lcom/hierynomus/smbj/session/Session;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/hierynomus/smbj/session/Session;", name: "connectShare", sig: "(Ljava/lang/String;)Lcom/hierynomus/smbj/share/Share;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/hierynomus/smbj/share/DiskShare;", name: "list", sig: "(Ljava/lang/String;)Ljava/util/List;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/DavResource;", name: "getContentLength", sig: "()Ljava/lang/Long;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/DavResource;", name: "getModified", sig: "()Ljava/util/Date;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/DavResource;", name: "getName", sig: "()Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/DavResource;", name: "getPath", sig: "()Ljava/lang/String;", instance: false, f: shim_str },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/DavResource;", name: "isDirectory", sig: "()Z", instance: false, f: shim_int },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/impl/OkHttpSardine;", name: "<init>", sig: "()V", instance: true, f: shim_void },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/impl/OkHttpSardine;", name: "list", sig: "(Ljava/lang/String;)Ljava/util/List;", instance: false, f: shim_obj },
    NativeEntry { class: "Lcom/thegrizzlylabs/sardineandroid/impl/OkHttpSardine;", name: "setCredentials", sig: "(Ljava/lang/String;Ljava/lang/String;)V", instance: false, f: shim_void },
    NativeEntry { class: "Lokhttp3/Credentials;", name: "basic", sig: "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;", instance: false, f: shim_str },
];
