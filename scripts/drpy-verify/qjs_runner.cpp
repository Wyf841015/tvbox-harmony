
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include "quickjs/quickjs.h"

static JSValue c_print(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
  for (int i = 0; i < argc; i++) {
    const char *s = JS_ToCString(ctx, argv[i]);
    if (s) { fputs(s, stdout); JS_FreeCString(ctx, s); }
    if (i + 1 < argc) fputc(' ', stdout);
  }
  fputc('\n', stdout);
  return JS_UNDEFINED;
}

// __napiHttp(url, optsJson) -> 同步 curl（模拟 ArkTS 侧的 C++ socket + mbedtls）
static std::string g_opts;  // 当前请求的 options JSON（由 JS 侧写入）

static JSValue c_http(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
  if (argc < 1) return JS_NewString(ctx, "");
  const char *u = JS_ToCString(ctx, argv[0]);
  std::string opts;
  if (argc > 1) { const char *o = JS_ToCString(ctx, argv[1]); if (o) { opts = o; JS_FreeCString(ctx, o); } }
  std::string out;
  if (u) {
    std::string cmd = "curl -sL --max-time 25 ";
    // 从 opts 里粗取 headers 的 key:value（够验证用）
    size_t hp = opts.find("\"headers\"");
    if (hp != std::string::npos) {
      size_t ob = opts.find('{', hp);
      size_t cb = opts.find('}', ob);
      if (ob != std::string::npos && cb != std::string::npos && cb > ob) {
        std::string hs = opts.substr(ob + 1, cb - ob - 1);
        size_t pos = 0;
        while (pos < hs.size()) {
          size_t q1 = hs.find('"', pos);
          if (q1 == std::string::npos) break;
          size_t q2 = hs.find('"', q1 + 1);
          size_t c1 = hs.find('"', q2 + 1);
          size_t c2 = hs.find('"', c1 + 1);
          if (q2 == std::string::npos || c1 == std::string::npos || c2 == std::string::npos) break;
          std::string k = hs.substr(q1 + 1, q2 - q1 - 1);
          std::string v = hs.substr(c1 + 1, c2 - c1 - 1);
          if (!k.empty() && k != "headers") { cmd += "-H \"" + k + ": " + v + "\" "; }
          pos = c2 + 1;
        }
      }
    }
    if (opts.find("\"headers\"") == std::string::npos) cmd += "-A 'Mozilla/5.0' ";
    cmd += "'";
    cmd += u;
    cmd += "'";
    FILE *p = popen(cmd.c_str(), "r");
    if (p) {
      char buf[16384];
      size_t n;
      while ((n = fread(buf, 1, sizeof(buf), p)) > 0) out.append(buf, n);
      pclose(p);
    }
    JS_FreeCString(ctx, u);
  }
  return JS_NewString(ctx, out.c_str());
}

int main(int argc, char** argv) {
  FILE* f = fopen(argv[1], "rb");
  fseek(f,0,SEEK_END); long n=ftell(f); fseek(f,0,SEEK_SET);
  char* buf = (char*)malloc(n+1); fread(buf,1,n,f); buf[n]=0; fclose(f);
  JSRuntime* rt = JS_NewRuntime();
  JS_NewContext(rt);
  JSContext* ctx = JS_NewContext(rt);
  JSValue g = JS_GetGlobalObject(ctx);
  JS_SetPropertyStr(ctx, g, "print", JS_NewCFunction(ctx, c_print, "print", 1));
  JS_SetPropertyStr(ctx, g, "__napiHttp", JS_NewCFunction(ctx, c_http, "__napiHttp", 2));
  JSValue con = JS_NewObject(ctx);
  JS_SetPropertyStr(ctx, con, "log", JS_NewCFunction(ctx, c_print, "log", 1));
  JS_SetPropertyStr(ctx, con, "error", JS_NewCFunction(ctx, c_print, "error", 1));
  JS_SetPropertyStr(ctx, g, "console", con);
  JS_FreeValue(ctx, g);
  JSValue v = JS_Eval(ctx, buf, n, "<drpy>", JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(v)) {
    JSValue e = JS_GetException(ctx);
    const char* m = JS_ToCString(ctx,e);
    printf("FATAL: %s\n", m);
    JS_FreeCString(ctx,m);
    JSValue st = JS_GetPropertyStr(ctx, e, "stack");
    const char* sk = JS_ToCString(ctx, st);
    if (sk) { printf("STACK: %s\n", sk); JS_FreeCString(ctx, sk); }
  }
  return 0;
}
