/**
 * libjvm_napi.cpp —— 在 HarmonyOS HAP 内嵌 JVM 跑 TVBox catvod spider 的 NAPI 桥。
 *
 * 范式来源：jadx 鸿蒙版（ohos_jadx）与官方《鸿蒙应用嵌入Java运行时》指南：
 *   ArkTS → NAPI(libjvm_napi.so) → JNI(JNI_CreateJavaVM) → 内嵌 JVM → SpiderRunner
 *
 * 设计要点（照抄 jadx 踩坑）：
 *  1. 只在进程内嵌 JVM（JNI_CreateJavaVM），不 fork/exec（鸿蒙 HAP 禁止 execv）
 *  2. libjvm.so 走 dlopen 动态加载，RPATH=$ORIGIN/jre/lib/server
 *  3. JNI 接口收窄为单个 call(String method, String[] args) → 返回 JSON 字符串
 *  4. 任何异常都返回 {"ok":false,"error":"..."}，绝不向 ArkTS 抛异常
 */
#include <napi/native_api.h>
#include <dlfcn.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <link.h>
#include <errno.h>
#include <cstring>
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <signal.h>
#include <setjmp.h>
#include <cstdarg>
#include <cstdint>
#include <new>
#include <fstream>
#include <jni.h>
#include <string>
#include <mutex>
#include <pthread.h>
#include <sched.h>
#include <sys/syscall.h>
#include <time.h>
#include <ucontext.h>

// 纯 Go dex2jar（javajive, MIT）——用 openharmony-sig ohos_golang_go fork 编的
// c-shared 库，TLSDESC 动态 TLS，musl 可 dlopen。绕过 Zero VM 解释器。
extern "C" char *ConvertDexToJar(const char *src, const char *dst);
extern "C" void FreeString(char *p);
#include <vector>
#include <map>
#include <cstdlib>
#include <atomic>
#include <climits>
#include <condition_variable>
#include <chrono>
#include <thread>

// JVM 启动崩溃由 HotSpot 自己的信号处理器接管；此前预留的 sigsetjmp 包装从未安装，
// 且 siglongjmp 跨 JNI 不安全，已移除以免误导。
// 说明：HotSpot 使用 SIGSEGV 实现隐式空指针检查/安全点轮询，OHOS musl sigchain 会把
// 这类由 JVM 自己接管的信号先报给 DfxFaultLogger（曾见 JVM_IHashCode 栈），进程未退出
// 且随后功能正常；真正需要防的是 DestroyJavaVM 后复用旧 JNIEnv/全局引用导致的悬空访问。

namespace {

/**
 * 调用闸门（借鉴 AMCL InvocationGate）：
 * - 正常状态允许新 JNI 调用进入，并原子递增在途计数；
 * - close() 后禁止新调用进入，在途调用自然结束后 idle() 才为 true；
 * - DestroyJavaVM 前必须 close + idle，防止「检查计数为 0」与新调用进入的竞态。
 */
class InvocationGate {
public:
    class Use {
    public:
        explicit Use(InvocationGate &gate) : gate_(gate) {
            unsigned value = gate_.state_.load(std::memory_order_acquire);
            while ((value & Closing) == 0 && (value & ~Closing) != Closing - 1) {
                if (gate_.state_.compare_exchange_weak(value, value + 1,
                                                       std::memory_order_acquire)) {
                    acquired_ = true;
                    break;
                }
            }
        }
        ~Use() {
            if (acquired_) gate_.state_.fetch_sub(1, std::memory_order_release);
        }
        explicit operator bool() const { return acquired_; }
        Use(const Use &) = delete;
        Use &operator=(const Use &) = delete;
    private:
        InvocationGate &gate_;
        bool acquired_ = false;
    };

    void close() { state_.fetch_or(Closing, std::memory_order_acq_rel); }
    void reopen() { state_.fetch_and(~Closing, std::memory_order_acq_rel); }
    bool idle() const {
        return state_.load(std::memory_order_acquire) == Closing;
    }
private:
    static constexpr unsigned Closing = 1u << 31;
    std::atomic<unsigned> state_{0};
};
static InvocationGate g_jvmGate;

/** JNI 异步调用并发闸：限制同时在跑的 JVM 调用数，避免并发源把 JVM 堆与 JNI 槽位打满。
 *  JS 侧 Promise.race 超时不会取消 native JNI，因此必须在 native 层限制在途数量。
 *  排队也有硬上限：排队超过 6s 立即失败，避免调用方超时后仍有大量僵尸任务排队进 JVM。 */
class JniCallLimiter {
public:
    explicit JniCallLimiter(int maximum, int waitMs = 6000) : maximum_(maximum), waitMs_(waitMs) {}
    bool acquire() {
        std::unique_lock<std::mutex> lk(mu_);
        if (!cv_.wait_for(lk, std::chrono::milliseconds(waitMs_),
                          [this]() { return active_ < maximum_; })) {
            return false;
        }
        ++active_;
        return true;
    }
    void release() {
        std::lock_guard<std::mutex> lk(mu_);
        if (active_ > 0) --active_;
        cv_.notify_one();
    }
private:
    std::mutex mu_;
    std::condition_variable cv_;
    int active_ = 0;
    const int maximum_;
    const int waitMs_;
};
static JniCallLimiter g_jniCallLimiter(4, 6000);

/** 每次异步 JNI 调用建立局部引用帧，退出统一释放，避免异常/早退路径泄露局部引用。 */
class JniLocalFrame {
public:
    explicit JniLocalFrame(JNIEnv *env, jint capacity = 64) : env_(env) {
        pushed_ = env_ != nullptr && env_->PushLocalFrame(capacity) == JNI_OK;
    }
    ~JniLocalFrame() {
        if (pushed_) env_->PopLocalFrame(nullptr);
    }
    JniLocalFrame(const JniLocalFrame &) = delete;
    JniLocalFrame &operator=(const JniLocalFrame &) = delete;
private:
    JNIEnv *env_;
    bool pushed_ = false;
};

// JVM 生命周期：创建失败（fatal）后禁止同进程重建；正常 Destroy 成功后允许切换回来重建。
enum JvmRuntimeState : int {
    JVM_FRESH = 0,
    JVM_CLAIMING = 1,
    JVM_READY = 2,
    JVM_STOPPING = 3,
    JVM_LOCKED = 4
};
static std::atomic<int> g_jvmRuntimeState{JVM_FRESH};
static pthread_t g_jvmCreatorThread{};
static bool g_jvmCreatorValid = false;

static std::mutex g_jvmStartMutex;  // 串行化 JreStart，避免并发重复 JNI_CreateJavaVM
// JVM 代际：Node/猫源切换会 DestroyJavaVM 后重新 JNI_CreateJavaVM。
// 常驻 libuv/FFRT worker 线程的 thread_local JNIEnv 若仍指向已销毁的旧 VM，
// 一旦复用就会在 libjvm.so 内访问已释放句柄（典型栈：JVM_IHashCode → SIGSEGV）。
static std::atomic<uint64_t> g_jvmGen{0};
// g_jvm 跨线程读写，改成原子指针避免 C++ 数据竞争。
static std::atomic<JavaVM *> g_jvm{nullptr};
JNIEnv *g_bootEnv = nullptr;
jclass g_runnerClass = nullptr;  // 主线程 FindClass 的全局引用（worker 线程 FindClass 可能失败）
std::string g_jreHome;
std::string g_jreDataHome;
std::string g_classPath;
std::string g_filesDir;
// JNIEnv 是线程绑定的：不能把启动线程的 env 保存给其他线程用。
// 每个线程按需 GetEnv/AttachCurrentThread 并线程局部缓存，且必须与当前 JVM 代际一致。
struct JniEnvHolder {
    JNIEnv *env = nullptr;
    JavaVM *owner = nullptr;
    uint64_t gen = 0;
    ~JniEnvHolder() {
        // 只对仍存活且与当前代际一致的 VM 做 Detach；旧 VM 已销毁时禁止调用其 DetachCurrentThread
        JavaVM *vm = g_jvm.load(std::memory_order_acquire);
        if (env != nullptr && owner != nullptr && vm != nullptr &&
            owner == vm && gen == g_jvmGen.load(std::memory_order_acquire)) {
            vm->DetachCurrentThread();
        }
        env = nullptr;
        owner = nullptr;
    }
};
static thread_local JniEnvHolder t_jniEnv;
static JNIEnv *getJniEnv() {
    JavaVM *vm = g_jvm.load(std::memory_order_acquire);
    if (vm == nullptr) return nullptr;
    const uint64_t gen = g_jvmGen.load(std::memory_order_acquire);
    if (t_jniEnv.env != nullptr) {
        if (t_jniEnv.owner == vm && t_jniEnv.gen == gen) return t_jniEnv.env;
        // 代际不匹配：丢弃旧 VM 的悬空 JNIEnv（不 Detach 已销毁 VM），重新附着新 VM
        t_jniEnv.env = nullptr;
        t_jniEnv.owner = nullptr;
        t_jniEnv.gen = 0;
    }
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) == JNI_OK) {
        t_jniEnv.env = env;
        t_jniEnv.owner = vm;
        t_jniEnv.gen = gen;
        return env;
    }
    // 必须以 daemon 线程 attach：否则 DestroyJavaVM 会等待这些常驻 worker 永挂
    if (vm->AttachCurrentThreadAsDaemon(reinterpret_cast<void **>(&env), nullptr) == JNI_OK) {
        t_jniEnv.env = env;
        t_jniEnv.owner = vm;
        t_jniEnv.gen = gen;
        return env;
    }
    return nullptr;
}
// 保持调用点写法不变：所有 g_env-> 都走线程安全的 getJniEnv()
#define g_env getJniEnv()

// 缓存 SpiderRunner 的静态方法 ID：JNI FindClass/GetStaticMethodID 每次调用都要查类表
static std::map<std::string, jmethodID> g_methodCache;
// 搜索/详情聚合会从多个 FFRT worker 线程并发进入，std::map 必须加锁。
static std::mutex g_methodCacheMutex;
static uint64_t g_methodGen = 0;
static jmethodID cachedMethod(const char *name, const char *sig) {
    const uint64_t gen = g_jvmGen.load(std::memory_order_acquire);
    std::lock_guard<std::mutex> lk(g_methodCacheMutex);
    if (g_runnerClass == nullptr) return nullptr;
    if (g_methodGen != gen) {
        g_methodCache.clear();
        g_methodGen = gen;
    }
    const std::string key = std::string(name) + "\u0000" + sig;
    auto it = g_methodCache.find(key);
    if (it != g_methodCache.end()) return it->second;
    JNIEnv *env = getJniEnv();
    if (env == nullptr) return nullptr;
    jmethodID mid = env->GetStaticMethodID(g_runnerClass, name, sig);
    if (mid != nullptr) g_methodCache[key] = mid;
    return mid;
}



// JNI_CreateJavaVM 函数指针（从 libjvm.so 动态取）
using CreateJavaVMFn = jint (*)(JavaVM **, void **, void *);

std::string jstringToStd(JNIEnv *env, jstring s) {
    if (s == nullptr) return "";
    const jsize len = env->GetStringLength(s);
    if (len <= 0) return "";
    std::vector<jchar> buf(static_cast<size_t>(len));
    env->GetStringRegion(s, 0, len, buf.data());
    std::string out;
    out.reserve(static_cast<size_t>(len) * 3);
    for (jsize i = 0; i < len; ++i) {
        unsigned int cp = buf[static_cast<size_t>(i)];
        // UTF-16 代理对合成补充字符（emoji / 生僻字）
        if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < len) {
            unsigned int lo = buf[static_cast<size_t>(i + 1)];
            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                ++i;
            }
        }
        // 【P2-2】孤立代理项替换为 U+FFFD，避免产出非法 UTF-8
        if (cp >= 0xD800 && cp <= 0xDFFF) cp = 0xFFFD;
        if (cp < 0x80) {
            out.push_back(static_cast<char>(cp));
        } else if (cp < 0x800) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp < 0x10000) {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }
    return out;
}

// 【AMCL 借鉴】标准 UTF-8 → JNI Modified UTF-8（CESU-8 变体）。
// NewStringUTF 要求 MUTF-8，不是标准 UTF-8：BMP（含中文）两者同形，但
//  1) 增补平面（U+10000+，如 emoji）标准是 4 字节，MUTF-8 须拆成 UTF-16 代理对、各编 3 字节（共 6 字节）；
//  2) U+0000 须编成 0xC0 0x80，不能出现串内 NUL。
// 把 4 字节标准 UTF-8 直接喂 NewStringUTF 属未定义行为（debug 版 HotSpot 会 abort，release 产坏串）。
// 非法字节不透传（对 NewStringUTF 同样是 UB），逐字节替换为 '?'。
static std::string toModifiedUtf8(const std::string &in) {
    std::string out;
    out.reserve(in.size() + 8);
    const unsigned char *s = reinterpret_cast<const unsigned char *>(in.data());
    const size_t n = in.size();
    size_t i = 0;
    while (i < n) {
        const unsigned char b0 = s[i];
        const bool cont1 = (i + 1 < n) && ((s[i + 1] & 0xC0U) == 0x80U);
        const bool cont2 = (i + 2 < n) && ((s[i + 2] & 0xC0U) == 0x80U);
        const bool cont3 = (i + 3 < n) && ((s[i + 3] & 0xC0U) == 0x80U);
        if (b0 < 0x80U) {
            if (b0 == 0x00U) {
                out.push_back(static_cast<char>(0xC0));
                out.push_back(static_cast<char>(0x80));
            } else {
                out.push_back(static_cast<char>(b0));
            }
            i += 1;
        } else if ((b0 & 0xE0U) == 0xC0U && cont1) {
            out.append(reinterpret_cast<const char *>(s + i), 2);
            i += 2;
        } else if ((b0 & 0xF0U) == 0xE0U && cont1 && cont2) {
            out.append(reinterpret_cast<const char *>(s + i), 3);
            i += 3;
        } else if ((b0 & 0xF8U) == 0xF0U && cont1 && cont2 && cont3) {
            const unsigned cp = (static_cast<unsigned>(b0 & 0x07U) << 18)
                              | (static_cast<unsigned>(s[i + 1] & 0x3FU) << 12)
                              | (static_cast<unsigned>(s[i + 2] & 0x3FU) << 6)
                              | static_cast<unsigned>(s[i + 3] & 0x3FU);
            if (cp >= 0x10000U && cp <= 0x10FFFFU) {
                const unsigned v = cp - 0x10000U;
                const unsigned hi = 0xD800U + (v >> 10);
                const unsigned lo = 0xDC00U + (v & 0x3FFU);
                out.push_back(static_cast<char>(0xE0U | (hi >> 12)));
                out.push_back(static_cast<char>(0x80U | ((hi >> 6) & 0x3FU)));
                out.push_back(static_cast<char>(0x80U | (hi & 0x3FU)));
                out.push_back(static_cast<char>(0xE0U | (lo >> 12)));
                out.push_back(static_cast<char>(0x80U | ((lo >> 6) & 0x3FU)));
                out.push_back(static_cast<char>(0x80U | (lo & 0x3FU)));
            } else {
                out.push_back('?');
            }
            i += 4;
        } else {
            out.push_back('?');
            i += 1;
        }
    }
    return out;
}

jstring stdToJstring(JNIEnv *env, const std::string &s) {
    const std::string mutf8 = toModifiedUtf8(s);
    return env->NewStringUTF(mutf8.c_str());
}

std::string escapeJson(const std::string &msg) {
    std::string out;
    out.reserve(msg.size() + 16);
    for (char c : msg) {
        if (c == '\\') out += "\\\\";
        else if (c == '"') out += "\\\"";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else if (c == '\t') out += "\\t";
        else if (static_cast<unsigned char>(c) < 0x20) {
            char buf[8];
            snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned char>(c));
            out += buf;
        } else out += c;
    }
    return out;
}

std::string err(const std::string &msg) {
    return "{\"ok\":false,\"error\":\"" + escapeJson(msg) + "\"}";
}

/**
 * 读取并清除当前挂起的 JNI 异常，返回 Throwable.toString() 的真实消息。
 * 原来只 ExceptionDescribe() 到 stderr 后返回泛化错误串，Java 侧真实异常
 * （类名+消息）被吞掉，只剩 "call threw exception" 无从定位。
 */
std::string takeJniException(JNIEnv *env) {
    if (env == nullptr || !env->ExceptionCheck()) return "";
    jthrowable ex = env->ExceptionOccurred();
    env->ExceptionClear();
    std::string msg;
    if (ex != nullptr) {
        jclass cls = env->GetObjectClass(ex);
        if (cls != nullptr) {
            jmethodID mid = env->GetMethodID(cls, "toString", "()Ljava/lang/String;");
            if (mid != nullptr) {
                jstring s = static_cast<jstring>(env->CallObjectMethod(ex, mid));
                if (env->ExceptionCheck()) env->ExceptionClear();
                else if (s != nullptr) { msg = jstringToStd(env, s); env->DeleteLocalRef(s); }
            } else {
                env->ExceptionClear();
            }
            env->DeleteLocalRef(cls);
        }
        env->DeleteLocalRef(ex);
    }
    return msg;
}

/** 基础错误串 + JNI 异常真实消息后缀（msg 为空时保持原样） */
std::string withJniDetail(const std::string &base, JNIEnv *env) {
    std::string detail = takeJniException(env);
    if (detail.empty()) return base;
    return base + ": " + detail;
}

napi_value napiRet(napi_env env, const std::string &s) {
    napi_value out;
    napi_create_string_utf8(env, s.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

// 【jadx 源码关键手段】HotSpot 的 vfprintf/exit/abort 钩子。
// JVM 启动阶段 fatal error 会打印到 stderr 后立即 exit，进程来不及被读。
// 用钩子同步写进全局 buffer，崩溃后重进 App 也能通过 readVmLog 读到真实原因。
static std::string g_vmLog;
static std::string g_vmLogPath;
static pthread_mutex_t g_vmLogMutex = PTHREAD_MUTEX_INITIALIZER;
static thread_local volatile sig_atomic_t t_vmLogLocked = 0;
struct VmLogGuard {
    bool held;
    VmLogGuard() {
        pthread_mutex_lock(&g_vmLogMutex);
        t_vmLogLocked = 1;
        held = true;
    }
    ~VmLogGuard() {
        if (held) {
            t_vmLogLocked = 0;
            pthread_mutex_unlock(&g_vmLogMutex);
        }
    }
};
// 若信号处理 siglongjmp 跳过了 vmLogWrite 的析构，由启动失败路径显式补解锁
static void releaseVmLogAfterLongjmp() {
    if (t_vmLogLocked) {
        t_vmLogLocked = 0;
        pthread_mutex_unlock(&g_vmLogMutex);
    }
}
static FILE *g_vmLogFp = nullptr;
static std::string g_vmLogOpenPath;
// 同步落盘一行到 jvm_vfprintf.log（钩子在 JVM fatal 后立即 _exit，必须 fflush 立即写）
static void vmLogWrite(const char *line) {
    VmLogGuard lk;
    g_vmLog += line; g_vmLog += "\n";
    if (!g_vmLogPath.empty()) {
        // 复用常驻 FILE*（进程内可能写入很多行），不再每行 fopen/fclose
        // 磁盘日志不能无限追加：JVM 长时间运行每轮 JIT/VerifyError 都写，
        // 文件涨到上限后 trunc 重写（内存 g_vmLog 下面已有 16000 截断）。
        static const long kMaxVmLogBytes = 256 * 1024;
        if (g_vmLogFp == nullptr || g_vmLogOpenPath != g_vmLogPath) {
            if (g_vmLogFp != nullptr) { fclose(g_vmLogFp); g_vmLogFp = nullptr; }
            g_vmLogFp = fopen(g_vmLogPath.c_str(), "a+");
            g_vmLogOpenPath = g_vmLogFp != nullptr ? g_vmLogPath : "";
        }
        if (g_vmLogFp != nullptr) {
            long sz = ftell(g_vmLogFp);
            if (sz < 0 || sz > kMaxVmLogBytes) {
                // 超过上限：截断重写，保留一句轮转标记，避免反复空文件
                freopen(g_vmLogPath.c_str(), "w", g_vmLogFp);
                fputs("[jvm] log rotated (size limit)\n", g_vmLogFp);
            }
            fseek(g_vmLogFp, 0, SEEK_END);
            fputs(line, g_vmLogFp);
            fputc('\n', g_vmLogFp);
            fflush(g_vmLogFp);
        }
    }
    if (g_vmLog.size() > 16000) g_vmLog = g_vmLog.substr(g_vmLog.size() - 16000);
}
static void vmLogResetPath(const std::string &path) {
    VmLogGuard lk;
    if (g_vmLogFp != nullptr) { fclose(g_vmLogFp); g_vmLogFp = nullptr; }
    g_vmLogOpenPath.clear();
    g_vmLogPath = path;
    if (!path.empty()) {
        FILE *f = fopen(path.c_str(), "w");
        if (f != nullptr) fclose(f);
    }
}
static int vmLogAppend(const char *fmt, va_list args) {
    char buf[2048];
    int n = vsnprintf(buf, sizeof(buf), fmt, args);
    if (n <= 0) return n;
    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r')) buf[--len] = '\0';
    if (len > 0) {
        std::string line = std::string("[jvm] ") + buf;
        vmLogWrite(line.c_str());
    }
    return n;
}
static jint JNICALL VmVfprintf(FILE *, const char *fmt, va_list args) {
    return vmLogAppend(fmt, args);
}
// ===== 启动期 JVM fatal 可恢复守卫 =====
// 不支持 JIT 的设备上 JNI_CreateJavaVM 会 fatal（HotSpot 调 exit/abort 钩子或直接致命信号），
// 原实现 _exit() 会整个 App 闪退。启动期用 sigsetjmp 兜住：钩子/致命信号只跳出本次启动并
// 返回错误，由上层回落解释模式，绝不杀进程。
static sigjmp_buf g_createJmp;
static volatile sig_atomic_t g_inCreate = 0;
static volatile sig_atomic_t g_createSig = 0;
static pid_t g_createTid = 0;
static char g_createFail[192] = {0};
static volatile sig_atomic_t g_faultPending = 0;
static volatile unsigned long g_faultPc = 0;
static volatile unsigned long g_faultLr = 0;
static volatile unsigned long g_faultSp = 0;
static volatile unsigned long g_faultAddr = 0;

static void setCreateFailLiteral(const char *msg) {
    if (msg == nullptr) return;
    size_t i = 0;
    while (msg[i] != '\0' && i + 1 < sizeof(g_createFail)) {
        g_createFail[i] = msg[i];
        i++;
    }
    g_createFail[i] = '\0';
}
static const int kGuardSigs[5] = {SIGSEGV, SIGILL, SIGBUS, SIGABRT, SIGFPE};
// 用实时信号把「非启动线程 fatal」/「create 超时」转发给启动线程，
// 由启动线程统一 siglongjmp 回收（跨线程 longjmp 是未定义行为）
static const int kForwardSig = SIGRTMIN + 2;
static const int kCreateTimeoutSec = 30;
static struct sigaction g_oldSigAct[5];
static struct sigaction g_oldForwardAct;
static bool g_sigGuardInstalled = false;
static unsigned char g_altStackBuf[65536];
// 【AMCL 借鉴】看门狗改为「条件变量 + 单调时钟 + 代际隔离 + join 收尾」。
// 旧实现是 pthread_detach + 200ms nanosleep 轮询 g_watchdogActive：进程内先 DestroyJavaVM 再
// 重建 JVM（Node↔TVBox 切换）时，旧看门狗可能没来得及看到 g_inCreate=0，跨到新一轮 create
// 上按自己的 30s 倒数向新 g_createTid 发 kForwardSig 造成误超时（叠加 JVM_LOCKED 会锁死会话）。
static pthread_mutex_t g_watchdogMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_watchdogCond;
static bool g_watchdogCondReady = false;
static bool g_watchdogStarted = false;
static bool g_watchdogStop = false;
static unsigned long long g_createGen = 0;  // 受 g_watchdogMutex 保护；仅当前代看门狗可触发超时
static pthread_t g_watchdogTid;

static pid_t currentTid() {
    return static_cast<pid_t>(syscall(SYS_gettid));
}

// 非启动线程发生 fatal / create 超时：把原因写进 g_createFail，再给启动线程发信号，
// 让启动线程在 sigsetjmp 处统一回收；当前线程挂起，绝不 _exit 杀掉整个 App。
static void forwardFatalToBootThread(const char *reason) {
    setCreateFailLiteral(reason);
    g_createSig = 99;
    pthread_kill(g_createTid, kForwardSig);
    while (g_inCreate) { sched_yield(); }
    syscall(SYS_exit, 0);
}

static bool ensureWatchdogCond() {
    if (g_watchdogCondReady) return true;
    pthread_condattr_t attr;
    if (pthread_condattr_init(&attr) != 0) return false;
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    const int rc = pthread_cond_init(&g_watchdogCond, &attr);
    pthread_condattr_destroy(&attr);
    g_watchdogCondReady = (rc == 0);
    return g_watchdogCondReady;
}

/** 启动看门狗：JNI_CreateJavaVM 卡住 30s 时唤醒启动线程返回错误，避免弹窗永久等待。
 *  arg = 本次 create 的代际号；只有 g_createGen 仍等于它且仍在 create 中才触发超时。 */
static void *jvmCreateWatchdog(void *arg) {
    const unsigned long long gen = static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(arg));
    struct timespec deadline{};
    if (clock_gettime(CLOCK_MONOTONIC, &deadline) != 0) return nullptr;
    deadline.tv_sec += kCreateTimeoutSec;
    pthread_mutex_lock(&g_watchdogMutex);
    while (!g_watchdogStop && g_createGen == gen) {
        const int rc = pthread_cond_timedwait(&g_watchdogCond, &g_watchdogMutex, &deadline);
        if (rc == ETIMEDOUT) {
            if (!g_watchdogStop && g_createGen == gen && g_inCreate) {
                snprintf(g_createFail, sizeof(g_createFail),
                         "JNI_CreateJavaVM timeout after %ds", kCreateTimeoutSec);
                g_createSig = 98;
                pthread_mutex_unlock(&g_watchdogMutex);
                pthread_kill(g_createTid, kForwardSig);
                return nullptr;
            }
            break;
        }
    }
    pthread_mutex_unlock(&g_watchdogMutex);
    return nullptr;
}

/** 停止并 join 上一轮看门狗（广播后会立即醒来，不会阻塞到 30s）；不允许 join 自己 */
static void stopCreateWatchdog() {
    pthread_t tid{};
    bool needJoin = false;
    pthread_mutex_lock(&g_watchdogMutex);
    g_watchdogStop = true;
    if (g_watchdogCondReady) pthread_cond_broadcast(&g_watchdogCond);
    if (g_watchdogStarted) {
        tid = g_watchdogTid;
        g_watchdogStarted = false;
        needJoin = !pthread_equal(tid, pthread_self());
    }
    pthread_mutex_unlock(&g_watchdogMutex);
    if (needJoin) pthread_join(tid, nullptr);
}

// 信号现场诊断：把 PC/LR/缺页地址与所在 .so+偏移写进错误串，便于真机定位 create 期崩溃。
static void formatFaultValues(char *out, size_t n, int sig,
                              unsigned long pc, unsigned long lr, unsigned long sp, unsigned long fault) {
    char pcInfo[192] = "?";
    Dl_info di{};
    if (pc != 0 && dladdr(reinterpret_cast<void *>(pc), &di) != 0 && di.dli_fname != nullptr) {
        unsigned long off = pc - reinterpret_cast<unsigned long>(di.dli_fbase);
        if (di.dli_sname != nullptr) {
            snprintf(pcInfo, sizeof(pcInfo), "%s+0x%lx(%s+0x%lx)", di.dli_fname, off,
                     di.dli_sname, pc - reinterpret_cast<unsigned long>(di.dli_saddr));
        } else {
            snprintf(pcInfo, sizeof(pcInfo), "%s+0x%lx", di.dli_fname, off);
        }
    }
    char lrInfo[192] = "?";
    Dl_info di2{};
    if (lr != 0 && dladdr(reinterpret_cast<void *>(lr), &di2) != 0 && di2.dli_fname != nullptr) {
        unsigned long off2 = lr - reinterpret_cast<unsigned long>(di2.dli_fbase);
        snprintf(lrInfo, sizeof(lrInfo), "%s+0x%lx", di2.dli_fname, off2);
    }
    snprintf(out, n, "fatal signal %d during JVM create pc=%s lr=%s addr=0x%lx sp=0x%lx",
             sig, pcInfo, lrInfo, fault, sp);
}

static void formatStoredCreateFault() {
    if (!g_faultPending) return;
    g_faultPending = 0;
    formatFaultValues(g_createFail, sizeof(g_createFail), static_cast<int>(g_createSig),
                      g_faultPc, g_faultLr, g_faultSp, g_faultAddr);
}

// 信号上下文只做异步安全操作：保存原始 PC/LR/SP/地址，格式化与 dladdr 延后到 longjmp 之后
static void jvmCreateSigHandler(int sig, siginfo_t *info, void *uctx) {
    if (sig == kForwardSig) {
        if (g_inCreate && currentTid() == g_createTid) siglongjmp(g_createJmp, 1);
        return;
    }
    if (g_inCreate && currentTid() == g_createTid) {
        g_createSig = sig;
#if defined(__aarch64__)
        ucontext_t *uc = reinterpret_cast<ucontext_t *>(uctx);
        if (uc != nullptr) {
            g_faultPc = reinterpret_cast<unsigned long>(uc->uc_mcontext.pc);
            g_faultSp = reinterpret_cast<unsigned long>(uc->uc_mcontext.sp);
            g_faultLr = reinterpret_cast<unsigned long>(uc->uc_mcontext.regs[30]);
            g_faultAddr = reinterpret_cast<unsigned long>(uc->uc_mcontext.fault_address);
        }
#else
        (void)uctx;
#endif
        if (g_faultAddr == 0 && info != nullptr) g_faultAddr = reinterpret_cast<unsigned long>(info->si_addr);
        g_faultPending = 1;
        setCreateFailLiteral("fatal signal during JVM create");
        siglongjmp(g_createJmp, 1);
    }
    if (g_inCreate) {
        forwardFatalToBootThread("fatal signal on non-boot thread during JVM create");
    }
    struct sigaction sa{};
    sa.sa_handler = SIG_DFL;
    sigemptyset(&sa.sa_mask);
    sigaction(sig, &sa, nullptr);
    raise(sig);
}
static void installCreateGuards() {
    if (!g_sigGuardInstalled) {
        stack_t ss{};
        ss.ss_sp = g_altStackBuf;
        ss.ss_size = sizeof(g_altStackBuf);
        ss.ss_flags = 0;
        sigaltstack(&ss, nullptr);
        struct sigaction sa{};
        sa.sa_sigaction = jvmCreateSigHandler;
        sigemptyset(&sa.sa_mask);
        sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
        for (int i = 0; i < 5; i++) {
            sigaction(kGuardSigs[i], &sa, &g_oldSigAct[i]);
        }
        sigaction(kForwardSig, &sa, &g_oldForwardAct);
        g_sigGuardInstalled = true;
    }
    stopCreateWatchdog();  // 收尾上一轮（正常不会残留，防御）
    g_createSig = 0;
    g_createFail[0] = '\0';
    g_createTid = currentTid();
    g_inCreate = 1;
    pthread_mutex_lock(&g_watchdogMutex);
    g_watchdogStop = false;
    g_createGen += 1;
    const unsigned long long gen = g_createGen;
    pthread_mutex_unlock(&g_watchdogMutex);
    if (ensureWatchdogCond() &&
        pthread_create(&g_watchdogTid, nullptr, jvmCreateWatchdog,
                       reinterpret_cast<void *>(static_cast<uintptr_t>(gen))) == 0) {
        pthread_mutex_lock(&g_watchdogMutex);
        g_watchdogStarted = true;
        pthread_mutex_unlock(&g_watchdogMutex);
    }
}

static void uninstallCreateGuards(bool restoreOld) {
    g_inCreate = 0;
    g_faultPending = 0;
    stopCreateWatchdog();
    if (g_sigGuardInstalled) {
        // 成功时由 HotSpot 接管信号，不恢复旧 handler；但标志必须复位，
        // 否则同进程第二次 JreStart（Node→TVBox）会跳过创建期守卫安装。
        if (restoreOld) {
            for (int i = 0; i < 5; i++) {
                sigaction(kGuardSigs[i], &g_oldSigAct[i], nullptr);
            }
            sigaction(kForwardSig, &g_oldForwardAct, nullptr);
        }
        g_sigGuardInstalled = false;
    }
}

// 运行期 JVM fatal(exit/abort 钩子) 在进程被 _exit 前写一个标记文件。
// 下次冷启动若看到该标记，JvmBoot 会把 JIT 自动降级为解释模式，避免 30s 后运行期崩溃形成循环闪退。
// 【AMCL 借鉴】标记写入可能发生在崩溃/signal 上下文，只使用 async-signal-safe 调用
// （open/write/close/time），不用 std::string/snprintf/堆分配；路径在 JreStart 阶段预拼好。
static char g_fatalMarkerPath[512] = {0};

static void UpdateFatalMarkerPath() {
    if (g_filesDir.empty()) { g_fatalMarkerPath[0] = '\0'; return; }
    const std::string p = g_filesDir + "/jvm_runtime_fatal.marker";
    if (p.size() < sizeof(g_fatalMarkerPath)) {
        memcpy(g_fatalMarkerPath, p.c_str(), p.size() + 1);
    } else {
        g_fatalMarkerPath[0] = '\0';
    }
}

static size_t AppendText(char *dst, size_t cap, size_t pos, const char *s) {
    if (s == nullptr) return pos;
    while (*s != '\0' && pos + 1 < cap) dst[pos++] = *s++;
    return pos;
}

static size_t AppendLong(char *dst, size_t cap, size_t pos, long value) {
    char tmp[24];
    int n = 0;
    unsigned long uv = value < 0 ? 0UL - static_cast<unsigned long>(value)
                                 : static_cast<unsigned long>(value);
    do {
        tmp[n++] = static_cast<char>('0' + (uv % 10));
        uv /= 10;
    } while (uv != 0 && n < static_cast<int>(sizeof(tmp)));
    if (value < 0 && pos + 1 < cap) dst[pos++] = '-';
    while (n > 0 && pos + 1 < cap) dst[pos++] = tmp[--n];
    return pos;
}

static void WriteRuntimeFatalMarker(const char *reason) {
    if (g_inCreate || g_fatalMarkerPath[0] == '\0') return;
    int fd = open(g_fatalMarkerPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return;
    char buf[320];
    size_t pos = 0;
    pos = AppendText(buf, sizeof(buf), pos, "time=");
    pos = AppendLong(buf, sizeof(buf), pos, static_cast<long>(time(nullptr)));
    pos = AppendText(buf, sizeof(buf), pos, " reason=");
    pos = AppendText(buf, sizeof(buf), pos, reason != nullptr ? reason : "unknown");
    if (pos + 1 < sizeof(buf)) buf[pos++] = '\n';
    const ssize_t ignored = write(fd, buf, pos);
    (void)ignored;
    fsync(fd);
    close(fd);
}

// ===== 【AMCL 借鉴】SIGABRT 观察者 + signal-safe crash-tail =====
// OHOS 信号走平台专用链：用 libc 导出的 add_special_signal_handler 挂观察者，
// 只把「SIGABRT 现场摘要 + jvm_vfprintf.log 最后 24KiB」写入 filesDir/jvm_crash_tail.log，
// 然后 return false 交回平台/原有 owner，不改变原有 abort 语义。
// handler 内只调用 open/lseek/read/write/close，无分配、无锁、无 stdio。
struct JvmSignalChainAction {
    bool (*sca_sigaction)(int, siginfo_t *, void *);
    sigset_t sca_mask;
    int sca_flags;
};
using AddSpecialSignalHandlerFn = void (*)(int, JvmSignalChainAction *);

static int g_crashTailFd = -1;
static std::atomic<bool> g_crashObserverReady{false};
static std::atomic_flag g_crashHandlerEntered = ATOMIC_FLAG_INIT;
static char g_crashSourceLog[512] = {0};

static void crashWriteBytes(const char *data, size_t length) {
    if (g_crashTailFd < 0 || data == nullptr || length == 0) return;
    size_t written = 0;
    while (written < length) {
        const ssize_t n = write(g_crashTailFd, data + written, length - written);
        if (n <= 0) break;
        written += static_cast<size_t>(n);
    }
}

static void crashWriteLiteral(const char *text) {
    if (text == nullptr) return;
    size_t len = 0;
    while (text[len] != '\0') ++len;
    crashWriteBytes(text, len);
}

static void crashWriteHex(const char *label, unsigned long value) {
    char line[96];
    size_t pos = 0;
    if (label != nullptr) {
        while (*label != '\0' && pos + 20 < sizeof(line)) line[pos++] = *label++;
    }
    line[pos++] = '0';
    line[pos++] = 'x';
    char tmp[20];
    int n = 0;
    if (value == 0) tmp[n++] = '0';
    while (value != 0 && n < 20) {
        const unsigned digit = static_cast<unsigned>(value & 0xF);
        tmp[n++] = static_cast<char>(digit < 10 ? '0' + digit : 'a' + (digit - 10));
        value >>= 4;
    }
    while (n > 0 && pos + 2 < sizeof(line)) line[pos++] = tmp[--n];
    if (pos + 1 < sizeof(line)) line[pos++] = '\n';
    crashWriteBytes(line, pos);
}

static void crashAppendTailFromLog() {
    if (g_crashSourceLog[0] == '\0') return;
    const int input = open(g_crashSourceLog, O_RDONLY | O_CLOEXEC);
    if (input < 0) return;
    const off_t tailSize = 24 * 1024;
    const off_t end = lseek(input, 0, SEEK_END);
    if (end < 0) { close(input); return; }
    const off_t start = end > tailSize ? end - tailSize : 0;
    if (lseek(input, start, SEEK_SET) < 0) { close(input); return; }
    static char buffer[24 * 1024];
    const ssize_t count = read(input, buffer, sizeof(buffer));
    close(input);
    if (count > 0) {
        crashWriteLiteral("\n===== jvm_vfprintf.log tail (signal-safe) =====\n");
        crashWriteBytes(buffer, static_cast<size_t>(count));
        crashWriteLiteral("\n===== tail end =====\n");
    }
}

static bool crashTailAbortObserver(int sig, siginfo_t *info, void *ctx) {
    (void) info;
    const int savedErrno = errno;
    if (!g_crashObserverReady.load(std::memory_order_acquire)) return false;
    if (g_crashHandlerEntered.test_and_set(std::memory_order_acquire)) {
        errno = savedErrno;
        return false;
    }
    crashWriteLiteral("\n===== SIGABRT observer (signal-safe) =====\n");
    crashWriteHex("SIGNAL=", static_cast<unsigned long>(sig));
    if (ctx != nullptr) {
#if defined(__aarch64__)
        const ucontext_t *uc = static_cast<const ucontext_t *>(ctx);
        crashWriteHex("PC=", static_cast<unsigned long>(uc->uc_mcontext.pc));
        crashWriteHex("FP=", static_cast<unsigned long>(uc->uc_mcontext.regs[29]));
        crashWriteHex("LR=", static_cast<unsigned long>(uc->uc_mcontext.regs[30]));
#endif
    }
    crashAppendTailFromLog();
    crashWriteLiteral("===== SIGABRT observer end =====\n");
    // 不 clear：OHOS abort 链可能对同一次崩溃二次投递 SIGABRT，保留标记保证只写一份现场；
    // 进程随后终止，不需要为下一次崩溃复位。
    errno = savedErrno;
    return false;
}

static void InstallCrashTailObserver(const std::string &sourceLogPath) {
    if (g_crashObserverReady.load(std::memory_order_acquire)) return;
    if (g_filesDir.empty()) return;
    if (sourceLogPath.size() >= sizeof(g_crashSourceLog)) return;
    memcpy(g_crashSourceLog, sourceLogPath.c_str(), sourceLogPath.size() + 1);
    if (g_crashTailFd >= 0) close(g_crashTailFd);
    const std::string tailPath = g_filesDir + "/jvm_crash_tail.log";
    g_crashTailFd = open(tailPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (g_crashTailFd < 0) {
        vmLogWrite(("[crash-tail] open failed errno=" + std::to_string(errno)).c_str());
        return;
    }
    crashWriteLiteral("TVBOX_JVM_CRASH_TAIL_V1\n");
    AddSpecialSignalHandlerFn addSpecial =
        reinterpret_cast<AddSpecialSignalHandlerFn>(dlsym(RTLD_DEFAULT, "add_special_signal_handler"));
    if (addSpecial == nullptr) {
        vmLogWrite("[crash-tail] add_special_signal_handler unavailable, observer skipped");
        return;
    }
    static JvmSignalChainAction action{};
    if (sigemptyset(&action.sca_mask) != 0) {
        vmLogWrite("[crash-tail] sigemptyset failed");
        return;
    }
    action.sca_flags = 0;
    action.sca_sigaction = &crashTailAbortObserver;
    g_crashHandlerEntered.clear(std::memory_order_release);
    g_crashObserverReady.store(true, std::memory_order_release);
    addSpecial(SIGABRT, &action);
    vmLogWrite("[crash-tail] SIGABRT observer installed");
}

// ===== 【AMCL 借鉴】OHOS 信号链 → HotSpot 同步异常桥 =====
// OHOS 用 sigchain 接管 SIGSEGV 等故障信号，DFX 先于 JVM 自己的 sigaction handler 拿到信号，
// 于是 JIT 的隐式空检查（ImplicitNullChecks）等靠 SIGSEGV 实现的同步异常无法转成 Java 异常，
// 直接崩应用（历史上因此加了 -XX:-ImplicitNullChecks 兜底）。
// 桥的做法：用 libc 导出的 add_special_signal_handler 把同步故障信号挂进特殊链最前面，
// 回调里调用 libjvm 导出的四参数 JVM_handle_linux_signal(sig, info, ctx, 0) 由 VM 判定：
//   - 返回值非 0：VM 已消费（转 NPE / 处理 safepoint / 栈溢出等），return true 终止信号链；
//   - 返回 0 且 si_code > 0（真实同步硬件故障、VM 不认）：以 abort_if_unrecognized=1
//     走 HotSpot 官方 fatal 路径（hs_err + abort 钩子），仍不认则 _exit(128+sig)，
//     绝不返回原处重试故障指令（否则信号死循环）。
// 约束（AMCL 历史教训，不要改回去）：不关 UsePollingPageSafepoint、不在 handler 里 mprotect、
// 不传 -XX:+AllowUserSignalHandlers（已由参数黑名单拦掉）。
using HotspotSignalHandlerFn = int (*)(int, siginfo_t *, void *, int);
static void *g_libjvmHandle = nullptr;
static HotspotSignalHandlerFn g_hotspotSignal = nullptr;
static std::atomic<bool> g_signalBridgeActive{false};
static bool g_signalBridgeChainInstalled = false;
static std::atomic<unsigned long long> g_signalBridgeHandled{0};
static std::atomic<unsigned long long> g_signalBridgeUnhandled{0};
static std::atomic<unsigned long long> g_signalBridgeDisabledHits{0};

static AddSpecialSignalHandlerFn ResolveAddSpecialHandler(std::string &why) {
    AddSpecialSignalHandlerFn fn = reinterpret_cast<AddSpecialSignalHandlerFn>(
        dlsym(RTLD_DEFAULT, "add_special_signal_handler"));
    if (fn == nullptr) why = "add_special_signal_handler missing";
    return fn;
}

static bool ResolveHotspotSignalHandler(std::string &why) {
    g_hotspotSignal = nullptr;
    void *h = g_libjvmHandle;
    if (h == nullptr) h = dlopen("libjvm.so", RTLD_NOW | RTLD_GLOBAL);
    if (h != nullptr) {
        g_hotspotSignal = reinterpret_cast<HotspotSignalHandlerFn>(
            dlvsym(h, "JVM_handle_linux_signal", "SUNWprivate_1.1"));
        if (g_hotspotSignal == nullptr) {
            g_hotspotSignal = reinterpret_cast<HotspotSignalHandlerFn>(
                dlsym(h, "JVM_handle_linux_signal"));
        }
    }
    if (g_hotspotSignal == nullptr) {
        g_hotspotSignal = reinterpret_cast<HotspotSignalHandlerFn>(
            dlsym(RTLD_DEFAULT, "JVM_handle_linux_signal"));
    }
    if (g_hotspotSignal == nullptr) {
        why = "JVM_handle_linux_signal missing";
        return false;
    }
    return true;
}

/** create 前判定桥的前置条件（libjvm 此时已 dlopen，符号可查）：不满足就让上层回落显式判空 */
static bool SignalBridgePrerequisites(std::string &why) {
    if (ResolveAddSpecialHandler(why) == nullptr) return false;
    return ResolveHotspotSignalHandler(why);
}

static bool jvmSyncSignalBridge(int sig, siginfo_t *info, void *ctx) {
    const int savedErrno = errno;
    if (!g_signalBridgeActive.load(std::memory_order_acquire) || g_hotspotSignal == nullptr) {
        g_signalBridgeDisabledHits.fetch_add(1, std::memory_order_relaxed);
        errno = savedErrno;
        return false;
    }
    HotspotSignalHandlerFn handler = g_hotspotSignal;
    const bool handled = (info != nullptr && ctx != nullptr) && handler(sig, info, ctx, 0) != 0;
    if (handled) {
        g_signalBridgeHandled.fetch_add(1, std::memory_order_relaxed);
        errno = savedErrno;
        return true;
    }
    // 未识别：si_code > 0 表示同步硬件故障（SEGV_MAPERR/ACCERR、BUS_*、ILL_*、FPE_*）；
    // si_code <= 0 是 kill/tgkill 发来的用户态信号，不属于同步故障，交还信号链。
    if (info != nullptr && ctx != nullptr && info->si_code > 0) {
        const unsigned long long n = g_signalBridgeUnhandled.fetch_add(1, std::memory_order_relaxed);
        if (n < 8) {
            crashWriteLiteral("\n===== JVM_UNHANDLED_SYNC_SIGNAL (signal-safe) =====\n");
            crashWriteHex("SIGNAL=", static_cast<unsigned long>(sig));
            crashWriteHex("FAULT=", reinterpret_cast<unsigned long>(info->si_addr));
#if defined(__aarch64__)
            const ucontext_t *uc = static_cast<const ucontext_t *>(ctx);
            crashWriteHex("PC=", static_cast<unsigned long>(uc->uc_mcontext.pc));
            crashWriteHex("LR=", static_cast<unsigned long>(uc->uc_mcontext.regs[30]));
#endif
            crashWriteLiteral("===== JVM_UNHANDLED_SYNC_SIGNAL end =====\n");
        }
        // 先写致命标记（async-signal-safe），下次冷启动 JvmBoot 会把 JIT 降级为解释模式
        WriteRuntimeFatalMarker("unhandled sync signal");
        if (handler(sig, info, ctx, 1) != 0) {
            errno = savedErrno;
            return true;
        }
        _exit(128 + sig);
    }
    errno = savedErrno;
    return false;
}

static void InstallJvmSignalBridge() {
    std::string why;
    AddSpecialSignalHandlerFn addSpecial = ResolveAddSpecialHandler(why);
    if (addSpecial == nullptr) {
        vmLogWrite(("[signal-bridge] skip: " + why).c_str());
        return;
    }
    if (!ResolveHotspotSignalHandler(why)) {
        vmLogWrite(("[signal-bridge] skip: " + why).c_str());
        return;
    }
    if (!g_signalBridgeChainInstalled) {
        static JvmSignalChainAction action{};
        if (sigemptyset(&action.sca_mask) != 0) {
            vmLogWrite("[signal-bridge] sigemptyset failed, bridge skipped");
            return;
        }
        action.sca_flags = 0;
        action.sca_sigaction = &jvmSyncSignalBridge;
        g_signalBridgeActive.store(true, std::memory_order_release);
        const int syncSignals[4] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE};
        for (int i = 0; i < 4; i++) addSpecial(syncSignals[i], &action);
        g_signalBridgeChainInstalled = true;
        vmLogWrite("[signal-bridge] installed (SIGSEGV/SIGBUS/SIGILL/SIGFPE -> JVM_handle_linux_signal)");
    } else {
        // DestroyJavaVM 后重新 create：特殊链注册仍在，只需重新激活并刷新符号
        g_signalBridgeActive.store(true, std::memory_order_release);
        vmLogWrite("[signal-bridge] reactivated for new JVM generation");
    }
}

static void DisableJvmSignalBridge() {
    if (g_signalBridgeChainInstalled) {
        g_signalBridgeActive.store(false, std::memory_order_release);
        vmLogWrite("[signal-bridge] disabled before DestroyJavaVM");
    }
}

// jadx 源码：exit/abort 钩子必须记录；启动期改为 siglongjmp 回收，运行期写致命标记后仍 _exit。
// 运行期先写标记再做日志：崩溃上下文里日志的 mutex/分配可能死锁，标记必须最先落盘。
static void JNICALL VmExit(jint code) {
    if (g_inCreate) {
        char b[64]; snprintf(b, sizeof(b), "[jvm] exit(%d)", static_cast<int>(code));
        vmLogWrite(b);
        if (currentTid() == g_createTid) {
            snprintf(g_createFail, sizeof(g_createFail), "JVM exit hook code=%d", static_cast<int>(code));
            siglongjmp(g_createJmp, 1);
        }
        forwardFatalToBootThread("JVM exit hook on non-boot thread");
    }
    char marker[64];
    snprintf(marker, sizeof(marker), "exit code=%d", static_cast<int>(code));
    if (code != 0) WriteRuntimeFatalMarker(marker);
    char b[64]; snprintf(b, sizeof(b), "[jvm] exit(%d)", static_cast<int>(code));
    vmLogWrite(b);
    _exit(code == 0 ? 1 : code);
}
static void JNICALL VmAbort() {
    if (g_inCreate) {
        vmLogWrite("[jvm] abort()");
        if (currentTid() == g_createTid) {
            snprintf(g_createFail, sizeof(g_createFail), "JVM abort hook");
            siglongjmp(g_createJmp, 1);
        }
        forwardFatalToBootThread("JVM abort hook on non-boot thread");
    }
    WriteRuntimeFatalMarker("abort()");
    vmLogWrite("[jvm] abort()");
    _exit(134);
}

/**
 * jreStart(jreSoHome, jreDataHome, classPath, bundleCodeDir, useInterpreter, filesDir)
 * useInterpreter: 1=加 -Xint 纯解释，0=默认 JIT
 * filesDir: 可写目录，用于 JVM hs_err 崩溃日志
 */
/** 检测当前进程是否有 RWX mmap 权限（JIT 必需）。必须在 dlopen(libjvm.so) 之前调用。 */
static bool ProbeJitRwx(std::string &detail) {
    const size_t sz = 4096;
    errno = 0;
    void *p = mmap(nullptr, sz, PROT_READ | PROT_WRITE | PROT_EXEC,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) {
        const int e = errno;
        detail = "mmap RWX failed errno=" + std::to_string(e) + " (" + strerror(e) + ")";
        return false;
    }
    unsigned char *b = static_cast<unsigned char *>(p);
    b[0] = 0x1a;
    errno = 0;
    const int protOk = mprotect(p, sz, PROT_READ | PROT_WRITE | PROT_EXEC);
    const int e = errno;
    munmap(p, sz);
    if (protOk != 0) {
        detail = "mprotect RWX failed errno=" + std::to_string(e) + " (" + strerror(e) + ")";
        return false;
    }
    return true;
}

/** 解析 HotSpot 堆大小（十进制 + 可选 K/M/G/T）；失败返回 false。 */
static bool ParseHeapBytesValue(const std::string &text, long long &bytes) {
    if (text.empty()) return false;
    size_t i = 0;
    unsigned long long value = 0;
    while (i < text.size() && text[i] >= '0' && text[i] <= '9') {
        const unsigned digit = static_cast<unsigned>(text[i] - '0');
        if (value > (static_cast<unsigned long long>(LLONG_MAX) - digit) / 10) return false;
        value = value * 10 + digit;
        ++i;
    }
    if (i == 0) return false;
    unsigned long long factor = 1;
    if (i < text.size()) {
        if (i + 1 != text.size()) return false;
        switch (text[i]) {
            case 'k': case 'K': factor = 1024ull; break;
            case 'm': case 'M': factor = 1024ull * 1024ull; break;
            case 'g': case 'G': factor = 1024ull * 1024ull * 1024ull; break;
            case 't': case 'T': factor = 1024ull * 1024ull * 1024ull * 1024ull; break;
            default: return false;
        }
    }
    if (value > static_cast<unsigned long long>(LLONG_MAX) / factor) return false;
    bytes = static_cast<long long>(value * factor);
    return true;
}

/**
 * 【AMCL 借鉴】jvm-options.txt 黑名单校验：这个文件可在真机热改、无重编，
 * 写错参数轻则 JNI_CreateJavaVM 直接失败，重则破坏信号链/在崩溃时 fork 命令僵死。
 * 在交给 HotSpot 前先把已知危险项拒掉，返回具体原因便于定位。
 */
static bool IsForbiddenJvmOption(const std::string &opt, std::string &why) {
    if (opt.empty() || opt[0] != '-') {
        // 不能是裸名称：JavaVMOption 里 "vfprintf"/"exit"/"abort" 是钩子注册语法，
        // 文件里出现会覆盖本工程注入的钩子，导致 fatal 原因丢失或退出路径被劫持。
        why = "must_start_with_dash";
        return true;
    }
    if (opt == "-XX:+AllowUserSignalHandlers") {
        why = "conflicts_with_ohos_signal_chain";
        return true;
    }
    if (opt == "-XX:-UsePollingPageSafepoint") {
        why = "disables_safepoint_polling";
        return true;
    }
    if (opt == "-XX:+ShowMessageBoxOnError") {
        why = "blocks_headless_crash_path";
        return true;
    }
    if (opt.rfind("-XX:OnError", 0) == 0 || opt.rfind("-XX:OnOutOfMemoryError", 0) == 0 ||
        opt.rfind("-XX:OnCrash", 0) == 0) {
        why = "forks_command_not_allowed_in_hap";
        return true;
    }
    if (opt.rfind("-agentlib:", 0) == 0 || opt.rfind("-agentpath:", 0) == 0 ||
        opt.rfind("-javaagent:", 0) == 0 || opt.rfind("-agent:", 0) == 0 ||
        opt.rfind("-Xrunjdwp", 0) == 0) {
        why = "native_agent_or_debugger_unsupported";
        return true;
    }
    return false;
}

/** 启动前校验 jvm-options.txt：黑名单与堆参数，避免非法项让 HotSpot 创建阶段直接 exit。 */
static bool ValidateJvmOptions(const std::vector<std::string> &opts, std::string &error) {
    long long maximum = 0, initial = 0, minimum = 0;
    bool hasMaximum = false, hasInitial = false, hasMinimum = false;
    error.clear();
    for (const auto &opt : opts) {
        std::string forbiddenWhy;
        if (IsForbiddenJvmOption(opt, forbiddenWhy)) {
            error = "option_forbidden:" + opt + " (" + forbiddenWhy + ")";
            return false;
        }
        enum Kind { None, Max, InitAndMin, Init, Min } kind = None;
        std::string value;
        if (opt.rfind("-Xmx", 0) == 0) { kind = Max; value = opt.substr(4); }
        else if (opt.rfind("-Xms", 0) == 0) { kind = InitAndMin; value = opt.substr(4); }
        else if (opt.rfind("-XX:MaxHeapSize=", 0) == 0) { kind = Max; value = opt.substr(16); }
        else if (opt.rfind("-XX:InitialHeapSize=", 0) == 0) { kind = Init; value = opt.substr(20); }
        else if (opt.rfind("-XX:MinHeapSize=", 0) == 0) { kind = Min; value = opt.substr(16); }
        if (kind == None) continue;
        long long bytes = 0;
        if (!ParseHeapBytesValue(value, bytes)) {
            error = "heap_size_invalid:" + opt;
            return false;
        }
        if (kind == Max) {
            if (bytes <= 0) { error = "heap_size_zero:" + opt; return false; }
            maximum = bytes; hasMaximum = true;
        } else if (kind == Min) {
            minimum = bytes; hasMinimum = true;
        } else {
            initial = bytes; hasInitial = true;
            if (kind == InitAndMin) { minimum = bytes; hasMinimum = true; }
        }
    }
    if (hasMinimum && hasMaximum && minimum > maximum) {
        error = "heap_minimum_exceeds_maximum";
        return false;
    }
    if (hasInitial && hasMaximum && initial > maximum) {
        error = "heap_initial_exceeds_maximum";
        return false;
    }
    return true;
}

napi_value JreStart(napi_env env, napi_callback_info info) {
    size_t argc = 7;
    napi_value args[7];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 4) return napiRet(env, err("jreStart needs 4-5 args"));
    // 串行化整个启动流程：判空与 JNI_CreateJavaVM 之间无其他线程能插入
    std::lock_guard<std::mutex> lk(g_jvmStartMutex);

    // 取字符串参数
    auto getStr = [&](napi_value v) -> std::string {
        size_t len = 0;
        napi_get_value_string_utf8(env, v, nullptr, 0, &len);
        // napi_get_value_string_utf8 会写 NUL 终止符，缓冲区需 len+1 字节（否则写 s[s.size()] 越界 UB）
        std::string s(len + 1, '\0');
        napi_get_value_string_utf8(env, v, &s[0], len + 1, &len);
        s.resize(len);
        return s;
    };
    g_jreHome = getStr(args[0]);
    g_jreDataHome = getStr(args[1]);
    g_classPath = getStr(args[2]);
    std::string bundleCodeDir = getStr(args[3]);
    int useInterpreter = 0;
    if (argc >= 5) napi_get_value_int32(env, args[4], &useInterpreter);
    if (argc >= 6) g_filesDir = getStr(args[5]);
    UpdateFatalMarkerPath();

    std::string ret;
    const int runtimeState = g_jvmRuntimeState.load(std::memory_order_acquire);
    if (g_jvm.load(std::memory_order_acquire) != nullptr) {
        ret = "{\"ok\":true,\"msg\":\"JVM already started\"}";
    } else if (runtimeState == JVM_STOPPING) {
        ret = err("JVM 正在停止中，请稍后重试 restart_required");
    } else if (runtimeState == JVM_LOCKED) {
        ret = err("JVM 启动失败后需要重新打开应用 (jvm_restart_required)");
    } else {
        std::string rwxDetail;
        if (useInterpreter == 0 && !ProbeJitRwx(rwxDetail)) {
            // 必须早于 dlopen(libjvm.so)：无 RWX 权限时 libjvm 的 .init_array 可能直接崩溃
            ret = err("JIT 不可用（无 RWX 权限），请选择解释模式: " + rwxDetail);
        } else {
        // libjvm_napi.so 已直接链接 libjvm.so（见 CMakeLists），JVM 及依赖随本 so 加载，
        // DT_NEEDED:libjvm.so 按 SONAME 解析（修 musl shortname 坑）。
        // 这里只需 dlsym 从全局符号表取 JNI_CreateJavaVM。
        // 【jadx 方式】libjvm.so 在 <javaHome>/lib/server/（libjvm_napi.so 同级的 jre/ 子目录）。
        // libjvm_napi.so 已 -L/-ljvm 链接它（SONAME=libjvm.so）+ RPATH=$ORIGIN/jre/lib/server，
        // HotSpot 从自身 .so 路径向上两级推导 java.home → 正好是 <jre>。
        std::string bc = bundleCodeDir;
        std::string parent = bc.substr(0, bc.find_last_of('/'));
        std::vector<std::string> candidates = {
            bc + "/libs/arm64-v8a/jre/lib/server", parent + "/libs/arm64-v8a/jre/lib/server",
            bc + "/libs/arm64/jre/lib/server",     parent + "/libs/arm64/jre/lib/server",  // 真机 abi 规范化为 arm64
            bc + "/libs/arm64-v8a", bc + "/libs/arm64",  // 兼容旧布局
            parent + "/libs/arm64-v8a", parent + "/libs/arm64",
        };
        std::string libDir;  // libjvm.so 所在目录
        for (const std::string &cand : candidates) {
            struct stat st;
            if (stat((cand + "/libjvm.so").c_str(), &st) == 0) { libDir = cand; break; }
        }
        std::string tried;
        for (const std::string &c : candidates) tried += c + " ";
        if (libDir.empty()) return napiRet(env, err("libjvm.so not found in: " + tried));
        // jre/lib 目录（预加载 JNI 依赖用）：libDir 的上一级就是 jre
        std::string jreLibDir = libDir;
        size_t pos = jreLibDir.rfind("/lib/server");
        if (pos != std::string::npos) jreLibDir = jreLibDir.substr(0, pos) + "/lib";

        // 【jadx 方式】预加载 jre/lib 下所有 JNI 依赖 .so（RTLD_GLOBAL）。
        // libjvm.so 内部按裸名 dlopen libjimage/libjava/libnio...，musl 下必须先把它们
        // 以绝对路径加载并注册 SONAME，否则 libjimage.so=NOT_LOADED，JVM 崩在 JNI_CreateJavaVM。
        DIR *dirp = opendir(jreLibDir.c_str());
        int preloaded = 0;
        std::string preloadFail;
        if (dirp != nullptr) {
            struct dirent *de;
            while ((de = readdir(dirp)) != nullptr) {
                std::string n = de->d_name;
                if (n.size() < 4 || n.substr(n.size() - 3) != ".so") continue;
                if (n == "libjvm.so") continue;  // libjvm 在 server/ 子目录，这里跳过
                std::string full = jreLibDir + "/" + n;
                void *h = dlopen(full.c_str(), RTLD_NOW | RTLD_GLOBAL);
                if (h != nullptr) preloaded++;
                else preloadFail += n + ":" + dlerror() + " | ";
            }
            closedir(dirp);
        }
        // libjvm_napi.so 已 NEEDED libjvm.so（链接成功），但 JNI_CreateJavaVM 是
        // SUNWprivate_1.1 私有版本符号，RTLD_DEFAULT 的 dlsym 搜不到。
        // 用 dlopen(libjvm.so) 拿句柄再 dlvsym 取私有版本符号。
        void *handle = dlopen("libjvm.so", RTLD_NOW | RTLD_GLOBAL);
        if (handle != nullptr) g_libjvmHandle = handle;
        CreateJavaVMFn create = nullptr;
        if (handle != nullptr) {
            create = reinterpret_cast<CreateJavaVMFn>(
                dlvsym(handle, "JNI_CreateJavaVM", "SUNWprivate_1.1"));
            if (create == nullptr) {
                create = reinterpret_cast<CreateJavaVMFn>(dlsym(handle, "JNI_CreateJavaVM"));
            }
        }
        if (create == nullptr) {
            ret = err(std::string("dlvsym JNI_CreateJavaVM failed: ") +
                (handle == nullptr ? dlerror() : "symbol not found"));
        } else {
                // 【jadx 关键】java.home 从 libjvm.so 实际加载路径用 dladdr 反推，
                // 与 HotSpot 自身推导一致（<home>/lib/server/libjvm.so 向上两级）。
                // 真机 abi 目录会规范化为 libs/arm64，不能用字符串猜。
                std::string jreHomeActual;
                {
                    Dl_info li{};
                    if (dladdr(reinterpret_cast<void *>(create), &li) != 0 && li.dli_fname != nullptr) {
                        std::string p = li.dli_fname;   // .../jre/lib/server/libjvm.so
                        size_t s = p.rfind("/lib/server/");
                        if (s != std::string::npos) jreHomeActual = p.substr(0, s);
                    }
                    if (jreHomeActual.empty()) jreHomeActual = libDir;  // 兜底
                }
                // java.home 指向裁剪 JRE（有 modules/conf），libjvm.so 从 jre/lib/server dlopen
                std::string homeOpt = "-Djava.home=" + jreHomeActual;
                std::string cpOpt = "-Djava.class.path=" + g_classPath;
                // 【jadx 经验·平台约定】/tmp 只读，user.home 默认 "?"；显式指定可写目录
                std::string tmpDir = g_filesDir.empty() ? "/data/storage/el1/base/cache" : g_filesDir;
                std::string tmpOpt = "-Djava.io.tmpdir=" + tmpDir;
                std::string userHomeOpt = "-Duser.home=" + tmpDir;
                // 【jadx 对齐】java.library.path 让 JNI 库（libjimage/libjava…）按路径解析；
                // headless 避免 AWT 在无显示服务的鸿蒙上初始化失败。
                std::string libPathOpt = "-Djava.library.path=" + jreHomeActual + "/lib";
                std::string headlessOpt = "-Djava.awt.headless=true";
                // Amns 系 native so 必须放在 HAP 的 libs/arm64-v8a（default namespace 可 dlopen），
                // 把目录传给 Java，System.load 遇到 .aowu* 时改从这里的 libawdm-v8.so 加载。
                // 直接复用已成功 dlopen libjvm.so 的目录反推 nativeLibraryDir：
                // libDir = <hap>/libs/arm64-v8a/jre/lib/server
                std::string nativeLibDir = libDir;
                size_t pj = nativeLibDir.rfind("/jre/lib/server");
                if (pj != std::string::npos) nativeLibDir = nativeLibDir.substr(0, pj);
                else {
                    pj = nativeLibDir.rfind("/lib/server");
                    if (pj != std::string::npos) nativeLibDir = nativeLibDir.substr(0, pj);
                }
                struct stat stNative;
                if (stat((nativeLibDir + "/libawdm-v8.so").c_str(), &stNative) != 0) {
                    std::string bcParent = bc.substr(0, bc.find_last_of('/'));
                    std::vector<std::string> nlCandidates = {
                        bc + "/libs/arm64-v8a", bcParent + "/libs/arm64-v8a",
                        bc + "/libs/arm64", bcParent + "/libs/arm64"
                    };
                    for (const std::string &c : nlCandidates) {
                        if (stat((c + "/libawdm-v8.so").c_str(), &stNative) == 0) { nativeLibDir = c; break; }
                    }
                }
                std::string nativeLibOpt = "-Dtvbox.nativeLibDir=" + nativeLibDir;
                // JVM option 精简：只留必要项，减少 JNI_ERR 诱因
                std::string xint = useInterpreter ? "-Xint" : "-Xshare:off";
                // 【关键】lmw-classes.jar 里大量 spider 是 DEX 转 class（加固/脱壳），
                // 字节码不规范，标准 JVM 验证器报 VerifyError/ClassFormatError。
                // -Xverify:none 关闭验证，实测 Douban/App99/Bili 从崩变成正常出数据。
                std::string noVerify = "-Xverify:none";
                // JVM options + jadx 的 vfprintf/exit/abort 钩子（拿 fatal error 真实原因）
                std::vector<JavaVMOption> vmOpts;
                auto addOpt = [&](std::string &s) {
                    JavaVMOption o{}; o.optionString = const_cast<char *>(s.c_str());
                    o.extraInfo = nullptr; vmOpts.push_back(o);
                };
                std::string errorFileOpt = "-XX:ErrorFile=" + tmpDir + "/hs_err_pid%p.log";
                addOpt(homeOpt); addOpt(cpOpt); addOpt(tmpOpt); addOpt(userHomeOpt);
                addOpt(libPathOpt); addOpt(headlessOpt); addOpt(nativeLibOpt);
                addOpt(errorFileOpt); addOpt(xint); addOpt(noVerify);
                // 【jadx 对齐】resfile/jvm-options.txt：每行一个 JVM option，
                // 空行/# 注释跳过。免重编译即可在真机试 -Xint、-XX:+PrintFlagsFinal 等。
                std::vector<std::string> extraOpts;
                {
                    // 【修复】HarmonyOS 沙箱不支持 ".." 路径穿越（实测
                    // <resfile>/jre/../jvm-options.txt 的 accessSync/ifstream 均失败），
                    // 必须直接用 <resfile>/jvm-options.txt。g_jreDataHome 是 <resfile>/jre，
                    // 这里显式去掉尾部 "/jre"，避免依赖 ".."。
                    std::string optDir = g_jreDataHome;
                    if (optDir.size() >= 4 && optDir.substr(optDir.size() - 4) == "/jre") {
                        optDir = optDir.substr(0, optDir.size() - 4);
                    }
                    std::string optFile = optDir + "/jvm-options.txt";
                    std::ifstream in(optFile.c_str());
                    std::string line;
                    while (std::getline(in, line)) {
                        while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t'))
                            line.pop_back();
                        size_t p = line.find_first_not_of(" \t");
                        if (p == std::string::npos || line[p] == '#') continue;
                        extraOpts.push_back(line.substr(p));
                    }
                    std::string optError;
                    if (!ValidateJvmOptions(extraOpts, optError)) {
                        return napiRet(env, err("JVM 参数无效: " + optError));
                    }
                    // 【信号桥兜底】jvm-options.txt 默认开 ImplicitNullChecks（JIT 隐式判空依赖
                    // SIGSEGV → HotSpot 信号处理）。若本机缺少信号桥前置条件（特殊信号链或
                    // JVM_handle_linux_signal 符号），追加 -XX:-ImplicitNullChecks 回落显式判空——
                    // 后出现的 flag 覆盖先出现的，保证不因平台差异把 JIT 陷阱变成崩溃。
                    {
                        std::string bridgeWhy;
                        if (SignalBridgePrerequisites(bridgeWhy)) {
                            vmLogWrite("[signal-bridge] prerequisites ok");
                        } else {
                            extraOpts.push_back("-XX:-ImplicitNullChecks");
                            vmLogWrite(("[signal-bridge] prerequisites unavailable (" + bridgeWhy +
                                        "), force -XX:-ImplicitNullChecks").c_str());
                        }
                    }
                    for (auto &o : extraOpts) addOpt(o);
                }
                JavaVMOption hook1{}; hook1.optionString = const_cast<char *>("vfprintf");
                hook1.extraInfo = reinterpret_cast<void *>(&VmVfprintf); vmOpts.push_back(hook1);
                JavaVMOption hook2{}; hook2.optionString = const_cast<char *>("exit");
                hook2.extraInfo = reinterpret_cast<void *>(&VmExit); vmOpts.push_back(hook2);
                JavaVMOption hook3{}; hook3.optionString = const_cast<char *>("abort");
                hook3.extraInfo = reinterpret_cast<void *>(&VmAbort); vmOpts.push_back(hook3);
                JavaVMInitArgs vmArgs{};
                vmArgs.version = JNI_VERSION_1_8;
                vmArgs.nOptions = static_cast<jint>(vmOpts.size());
                vmArgs.options = vmOpts.data();
                vmArgs.ignoreUnrecognized = JNI_FALSE;  // jadx 用 FALSE，不吞错误
                g_vmLog.clear();
                if (!extraOpts.empty()) vmLogWrite(("[jvm] jvm-options.txt: " + std::to_string(extraOpts.size()) + " opts").c_str());
                vmLogResetPath(tmpDir + "/jvm_vfprintf.log");  // 关闭旧 fd 并清空上次
                vmLogWrite(("[preload] ok=" + std::to_string(preloaded) + " fail=" + preloadFail).c_str());
                // jadx经验：JVM stderr 也重定向到文件（双保险）
                std::string logPath = tmpDir + "/jvm_boot.log";
                int savedOut = dup(1), savedErr = dup(2);
                int logFd = open(logPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0666);
                if (logFd >= 0) { dup2(logFd, 1); dup2(logFd, 2); }
                // 【AMCL 借鉴】musl/HarmonyOS 沙箱默认 C locale 可能是 ASCII，HotSpot 在
                // JNI_CreateJavaVM 期间会读环境变量决定 native 层编码，中文路径/classpath 可能被
                // 编坏（-Dfile.encoding / -Dsun.jnu.encoding 只覆盖 Java 层，属双保险）。
                // 必须在 create 之前设置；不依赖 setlocale，libc 层改环境即可。
                {
                    const char *oldLang = getenv("LANG");
                    const char *oldLcAll = getenv("LC_ALL");
                    std::string locLog = std::string("[jvm] locale before create: LANG=")
                        + (oldLang ? oldLang : "(null)") + " LC_ALL="
                        + (oldLcAll ? oldLcAll : "(null)");
                    if (setenv("LC_ALL", "en_US.UTF-8", 1) != 0 ||
                        setenv("LANG", "en_US.UTF-8", 1) != 0) {
                        vmLogWrite((locLog + " setenv failed errno=" + std::to_string(errno)).c_str());
                    } else {
                        vmLogWrite((locLog + " -> LANG/LC_ALL=en_US.UTF-8").c_str());
                    }
                }
                // 启动期守卫：JVM fatal(exit/abort 钩子或致命信号)只跳出本次启动，不杀进程
                installCreateGuards();
                g_jvmRuntimeState.store(JVM_CLAIMING, std::memory_order_release);
                g_jvm.store(nullptr, std::memory_order_release);
                g_bootEnv = nullptr;
                JavaVM *createdVm = nullptr;
                JNIEnv *createdEnv = nullptr;
                jint rc = JNI_ERR;
                if (sigsetjmp(g_createJmp, 1) == 0) {
                    rc = create(&createdVm, reinterpret_cast<void **>(&createdEnv), &vmArgs);
                } else {
                    releaseVmLogAfterLongjmp();
                    formatStoredCreateFault();
                    vmLogWrite((std::string("[jvm] create aborted, recovered: ") + g_createFail).c_str());
                    rc = JNI_ERR;
                }
                bool createFatal = (g_createSig != 0) || (g_createFail[0] != '\0');
                bool createOk = (rc == JNI_OK && createdVm != nullptr && createdEnv != nullptr && !createFatal);
                // 成功则由 HotSpot 自己的信号处理器接管；失败才还原旧的
                uninstallCreateGuards(!createOk);
                // 恢复 fd（崩溃时不会执行这里，但日志已写进文件）
                fflush(nullptr);
                if (logFd >= 0) { dup2(savedOut, 1); dup2(savedErr, 2); close(logFd); }
                close(savedOut); close(savedErr);
                // 【jadx 对齐诊断】HotSpot 从 libjvm.so 自身路径向上两级推导 java.home。
                // 若实际加载路径不是 <jre>/lib/server/libjvm.so，modules 就找不到 → 记进日志。
                {
                    Dl_info vi{};
                    if (dladdr(reinterpret_cast<void *>(create), &vi) != 0 && vi.dli_fname != nullptr) {
                        vmLogWrite(("[diag] libjvm loaded from: " + std::string(vi.dli_fname)).c_str());
                    } else {
                        vmLogWrite("[diag] dladdr(create) failed");
                    }
                    vmLogWrite(("[diag] -Djava.home=" + jreHomeActual).c_str());
                }
                // 注意：g_env 是 getJniEnv() 宏，依赖 g_jvm 已发布；此处必须用 create() 返回的
                // 局部 createdVm/createdEnv 判断，否则 g_jvm 尚未赋值会导致创建成功也被判失败。
                if (rc != JNI_OK || createdVm == nullptr || createdEnv == nullptr || createFatal) {
                    std::string fatalDetail;
                    if (createFatal) {
                        fatalDetail = " fatal=" + std::string(g_createFail[0] != '\0' ? g_createFail : "unknown");
                        if (g_createSig != 0) fatalDetail += " sig=" + std::to_string(static_cast<int>(g_createSig));
                    }
                    ret = err("JNI_CreateJavaVM failed rc=" + std::to_string(rc) + fatalDetail +
                              " jvm_restart_required");
                    g_jvm.store(nullptr, std::memory_order_release);
                    g_bootEnv = nullptr;
                    // 【AMCL RuntimeOnce】一旦进入 JNI_CreateJavaVM 就锁定：HotSpot 只保证每进程
                    // 一个 JavaVM，创建失败后（哪怕无 fatal 标记）也可能已半初始化，
                    // 同进程再次尝试会崩；必须重启应用（JvmBoot 见 jvm_restart_required 不再重试）。
                    // 未进入 create 的失败（参数校验/RWX 探测）不会走到这里，仍可回落解释模式。
                    g_jvmRuntimeState.store(JVM_LOCKED, std::memory_order_release);
                } else {
                    g_jvm.store(createdVm, std::memory_order_release);
                    g_bootEnv = createdEnv;
                    g_jvmCreatorThread = pthread_self();
                    g_jvmCreatorValid = true;
                    // worker 线程 FindClass() 可能找不到主 classpath 里的 SpiderRunner：
                    // 必须在开放调用闸门/发布 READY 之前用 createdEnv 取全局引用，失败则锁定不发布。
                    jclass localRunner = createdEnv->FindClass("SpiderRunner");
                    if (localRunner == nullptr) {
                        createdEnv->ExceptionClear();
                        vmLogWrite("[jvm] FindClass(SpiderRunner) failed, lock runtime");
                        ret = err("JNI_CreateJavaVM succeeded but FindClass(SpiderRunner) failed jvm_restart_required");
                        g_jvm.store(nullptr, std::memory_order_release);
                        g_bootEnv = nullptr;
                        g_jvmCreatorValid = false;
                        g_jvmRuntimeState.store(JVM_LOCKED, std::memory_order_release);
                    } else {
                        {
                            std::lock_guard<std::mutex> lk(g_methodCacheMutex);
                            g_runnerClass = static_cast<jclass>(createdEnv->NewGlobalRef(localRunner));
                            g_methodCache.clear();
                        }
                        createdEnv->DeleteLocalRef(localRunner);
                        g_jvmGen.fetch_add(1, std::memory_order_release);
                        // 运行期崩溃诊断：JVM 起来后挂 SIGABRT 观察者（失败只记日志，不影响启动）
                        InstallCrashTailObserver(tmpDir + "/jvm_vfprintf.log");
                        // 同步故障信号桥：让 JIT 的隐式空检查等 SIGSEGV 语义回到 HotSpot 处理
                        InstallJvmSignalBridge();
                        // 全部初始化完成后再发布 READY/开放闸门，避免窗口期并发调用看到空 runnerClass/旧代际
                        g_jvmRuntimeState.store(JVM_READY, std::memory_order_release);
                        g_jvmGate.reopen();
                        ret = "{\"ok\":true,\"msg\":\"JVM started\",\"preloadedSo\":" +
                              std::to_string(preloaded) + ",\"preloadFail\":\"" + preloadFail + "\"}";
                    }
                }
            }
            }
        }
    napi_value out;
    napi_create_string_utf8(env, ret.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

/**
 * call(spiderClass, method, ext, arg1, arg2) —— 通过反射调用 SpiderRunner。
 * 返回 SpiderRunner 输出的 JSON 字符串（原始 JSON，不含 ok 包装）。
 */
napi_value Call(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto getStr = [&](napi_value v) -> std::string {
        size_t len = 0;
        napi_get_value_string_utf8(env, v, nullptr, 0, &len);
        // napi_get_value_string_utf8 会写 NUL 终止符，缓冲区需 len+1 字节（否则写 s[s.size()] 越界 UB）
        std::string s(len + 1, '\0');
        napi_get_value_string_utf8(env, v, &s[0], len + 1, &len);
        s.resize(len);
        return s;
    };
    std::string spiderClass = argc > 0 ? getStr(args[0]) : "com.github.catvod.spider.HJZhenCai";
    std::string method = argc > 1 ? getStr(args[1]) : "home";
    std::string ext = argc > 2 ? getStr(args[2]) : "";
    std::string arg1 = argc > 3 ? getStr(args[3]) : "";
    std::string arg2 = argc > 4 ? getStr(args[4]) : "";

    std::string ret;
    if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        // 找 SpiderRunner.call(String,String,String,String,String) —— 见 Java 侧新增的静态方法
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("call", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                ret = err("GetStaticMethodID call failed");
            } else {
                jstring jSpider = stdToJstring(g_env, spiderClass);
                jstring jMethod = stdToJstring(g_env, method);
                jstring jExt = stdToJstring(g_env, ext);
                jstring jA1 = stdToJstring(g_env, arg1);
                jstring jA2 = stdToJstring(g_env, arg2);
                jstring result = static_cast<jstring>(g_env->CallStaticObjectMethod(
                    runner, mid, jSpider, jMethod, jExt, jA1, jA2));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.call threw exception", g_env));
                } else {
                    ret = jstringToStd(g_env, result);
                }
                g_env->DeleteLocalRef(jSpider);
                g_env->DeleteLocalRef(jMethod);
                g_env->DeleteLocalRef(jExt);
                g_env->DeleteLocalRef(jA1);
                g_env->DeleteLocalRef(jA2);
                if (result != nullptr) g_env->DeleteLocalRef(result);
            }
            g_env->DeleteLocalRef(runner);
        }
    }
    napi_value out;
    napi_create_string_utf8(env, ret.c_str(), NAPI_AUTO_LENGTH, &out);
    return out;
}

/** 共用：取 napi 字符串数组 */
static std::string napiGetStr(napi_env env, napi_value v) {
    size_t len = 0;
    napi_get_value_string_utf8(env, v, nullptr, 0, &len);
    // napi_get_value_string_utf8 会写 NUL 终止符，缓冲区需 len+1 字节
    std::string s(len + 1, '\0');
    napi_get_value_string_utf8(env, v, &s[0], len + 1, &len);
    s.resize(len);
    return s;
}

/**
 * convert(dexPath, outJarPath) —— 用内置 dex2jar 把站点 jar 解出的 classes.dex 转成 class jar。
 * 返回 {"ok":true,"ms":N} 或 {"ok":false,"error":"..."}。
 */
napi_value Convert(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string dexPath = argc > 0 ? napiGetStr(env, args[0]) : "";
    std::string outJar = argc > 1 ? napiGetStr(env, args[1]) : "";
    std::string ret;
    if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("convert", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                ret = err("GetStaticMethodID convert failed");
            } else {
                jstring jDex = stdToJstring(g_env, dexPath);
                jstring jOut = stdToJstring(g_env, outJar);
                jstring result = static_cast<jstring>(g_env->CallStaticObjectMethod(runner, mid, jDex, jOut));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.convert threw exception", g_env));
                } else {
                    ret = jstringToStd(g_env, result);
                }
                g_env->DeleteLocalRef(jDex);
                g_env->DeleteLocalRef(jOut);
                if (result != nullptr) g_env->DeleteLocalRef(result);
            }
            g_env->DeleteLocalRef(runner);
        }
    }
    return napiRet(env, ret);
}

/**
 * callJar(jarPath, spiderClass, method, ext, arg1, arg2) —— 用 child-first URLClassLoader
 * 加载站点自带 jar（dex2jar 转换产物）里的 spider 类并调用（TVBox DexClassLoader 的 JVM 等价物）。
 */
napi_value CallJar(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string jarPath = argc > 0 ? napiGetStr(env, args[0]) : "";
    std::string spiderClass = argc > 1 ? napiGetStr(env, args[1]) : "";
    std::string method = argc > 2 ? napiGetStr(env, args[2]) : "home";
    std::string ext = argc > 3 ? napiGetStr(env, args[3]) : "";
    std::string arg1 = argc > 4 ? napiGetStr(env, args[4]) : "";
    std::string arg2 = argc > 5 ? napiGetStr(env, args[5]) : "";
    std::string ret;
    if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("callJar", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                ret = err("GetStaticMethodID callJar failed");
            } else {
                jstring jJar = stdToJstring(g_env, jarPath);
                jstring jSpider = stdToJstring(g_env, spiderClass);
                jstring jMethod = stdToJstring(g_env, method);
                jstring jExt = stdToJstring(g_env, ext);
                jstring jA1 = stdToJstring(g_env, arg1);
                jstring jA2 = stdToJstring(g_env, arg2);
                jstring result = static_cast<jstring>(g_env->CallStaticObjectMethod(
                    runner, mid, jJar, jSpider, jMethod, jExt, jA1, jA2));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.callJar threw exception", g_env));
                } else {
                    ret = jstringToStd(g_env, result);
                }
                g_env->DeleteLocalRef(jJar);
                g_env->DeleteLocalRef(jSpider);
                g_env->DeleteLocalRef(jMethod);
                g_env->DeleteLocalRef(jExt);
                g_env->DeleteLocalRef(jA1);
                g_env->DeleteLocalRef(jA2);
                if (result != nullptr) g_env->DeleteLocalRef(result);
            }
            g_env->DeleteLocalRef(runner);
        }
    }
    return napiRet(env, ret);
}

/**
 * guardWarmup(jarPath, waitMs) —— guard payload 的配置中心远程配置预热。
 * 对应 SpiderRunner.guardWarmup(String, long)：后台跑 merge.c0.f.x()，最多等 waitMs 让 b0.f.y 就绪。
 */
napi_value GuardWarmup(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string jarPath = argc > 0 ? napiGetStr(env, args[0]) : "";
    int64_t waitMs = 10000;
    if (argc > 1) {
        napi_get_value_int64(env, args[1], &waitMs);
    }
    std::string ret;
    if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("guardWarmup", "(Ljava/lang/String;J)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                ret = err("GetStaticMethodID guardWarmup failed");
            } else {
                jstring jJar = stdToJstring(g_env, jarPath);
                jstring result = static_cast<jstring>(g_env->CallStaticObjectMethod(runner, mid, jJar, (jlong) waitMs));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.guardWarmup threw exception", g_env));
                } else {
                    ret = result != nullptr ? jstringToStd(g_env, result) : "null";
                }
                g_env->DeleteLocalRef(jJar);
                if (result != nullptr) g_env->DeleteLocalRef(result);
            }
            g_env->DeleteLocalRef(runner);
        }
    }
    return napiRet(env, ret);
}

// ===== 异步 NAPI：callAsync / callJarAsync / convertAsync =====
// 同步 NAPI 会阻塞 JS 主线程（dex2jar 转换数十秒 + 每个 spider 的网络调用），
// 鸿蒙会把长时间无响应的应用杀掉（现场只有 jvm_boot.log，无 fatal 日志）。
// 【FFRT 隔离】旧实现用 napi_create_async_work，底层占用 libuv/FFRT Qos worker；
// 卡死 16~25s 的 JVM spider 调用会把 FFRT worker 栈长期钉在 libjvm.so，拖垮 UI/网络任务
// 并出现 FFRT 5s/30s 超时。现在改为独立 std::thread 执行 JNI + napi_threadsafe_function 回传结果，
// 彻底不占 FFRT 线程池；JS 侧 await Promise 语义不变。
struct JvmAsyncJob {
    int kind;  // 0=call 1=callJar 2=convert 3=guardWarmup 4=callProxy 5=setPanCredentials 6=getPanCredentials
    std::string args[7];
    std::string result;
    napi_deferred deferred = nullptr;
    napi_threadsafe_function tsfn = nullptr;
};
using JvmAsyncJobPtr = std::shared_ptr<JvmAsyncJob>;

static std::string jvmAsyncInvoke(JNIEnv *je, int kind, const std::string *args) {
    bool localClass = false;
    jclass runner = g_runnerClass;
    if (runner == nullptr) {
        runner = je->FindClass("SpiderRunner");
        localClass = true;
    }
    if (runner == nullptr) { je->ExceptionClear(); return err("FindClass SpiderRunner failed"); }
    std::string out;
    if (kind == 0) {
        // 第 6 个参数（extend JSON）非空时走带 arg3 的重载，否则保持旧签名
        const bool withExt = args[5].length() > 0;
        const char *sig = withExt
            ? "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;"
            : "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;";
        // 【性能】走线程安全的 methodID 缓存：搜索/详情聚合会并发进入，避免每次查方法表。
        // g_runnerClass 为空时（极少数兜底路径）才退回运行时查找。
        jmethodID mid = (g_runnerClass != nullptr && !localClass)
            ? cachedMethod("call", sig)
            : je->GetStaticMethodID(runner, "call", sig);
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID call failed"); }
        jstring a0 = stdToJstring(je, args[0]); jstring a1 = stdToJstring(je, args[1]);
        jstring a2 = stdToJstring(je, args[2]); jstring a3 = stdToJstring(je, args[3]);
        jstring a4 = stdToJstring(je, args[4]); jstring a5 = withExt ? stdToJstring(je, args[5]) : nullptr;
        jstring res = withExt
            ? static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, a0, a1, a2, a3, a4, a5))
            : static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, a0, a1, a2, a3, a4));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.call threw exception", je)); }
        else { out = jstringToStd(je, res); }
        je->DeleteLocalRef(a0); je->DeleteLocalRef(a1); je->DeleteLocalRef(a2);
        je->DeleteLocalRef(a3); je->DeleteLocalRef(a4);
        if (a5 != nullptr) je->DeleteLocalRef(a5);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 1) {
        const bool withExt = args[6].length() > 0;
        const char *sig = withExt
            ? "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;"
            : "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;";
        // 【性能】同 call 分支：复用缓存的 methodID，避免并发调用重复查方法表。
        jmethodID mid = (g_runnerClass != nullptr && !localClass)
            ? cachedMethod("callJar", sig)
            : je->GetStaticMethodID(runner, "callJar", sig);
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID callJar failed"); }
        jstring a0 = stdToJstring(je, args[0]); jstring a1 = stdToJstring(je, args[1]);
        jstring a2 = stdToJstring(je, args[2]); jstring a3 = stdToJstring(je, args[3]);
        jstring a4 = stdToJstring(je, args[4]); jstring a5 = stdToJstring(je, args[5]);
        jstring a6 = withExt ? stdToJstring(je, args[6]) : nullptr;
        jstring res = withExt
            ? static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, a0, a1, a2, a3, a4, a5, a6))
            : static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, a0, a1, a2, a3, a4, a5));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.callJar threw exception", je)); }
        else { out = jstringToStd(je, res); }
        je->DeleteLocalRef(a0); je->DeleteLocalRef(a1); je->DeleteLocalRef(a2);
        je->DeleteLocalRef(a3); je->DeleteLocalRef(a4); je->DeleteLocalRef(a5);
        if (a6 != nullptr) je->DeleteLocalRef(a6);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 3) {
        // guardWarmup(jarPath, waitMs)：从 native 线程执行，避免主线程最长等 15s
        jmethodID mid = cachedMethod("guardWarmup", "(Ljava/lang/String;J)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID guardWarmup failed"); }
        jstring jJar = stdToJstring(je, args[0]);
        jlong waitMs = (jlong)strtoll(args[1].c_str(), nullptr, 10);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, jJar, waitMs));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.guardWarmup threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : "null"; }
        je->DeleteLocalRef(jJar);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 5) {
        // setPanCredentials(json)：凭证同步走 worker 线程，不在主线程做 JNI 调用
        jmethodID mid = cachedMethod("setPanCredentials", "(Ljava/lang/String;)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID setPanCredentials failed"); }
        jstring jInput = stdToJstring(je, args[0]);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, jInput));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.setPanCredentials threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : "null"; }
        je->DeleteLocalRef(jInput);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 6) {
        // getPanCredentials()：只读回读 JVM 内 Wex_* 凭证，无参数、返回 JSON 字符串
        jmethodID mid = cachedMethod("getPanCredentials", "()Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID getPanCredentials failed"); }
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.getPanCredentials threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : "{\"ok\":false,\"error\":\"null result\"}"; }
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 7) {
        // dumpThreads：调用超时诊断，把 Java 线程栈写到 filesDir/jvm_threads.log
        jmethodID mid = cachedMethod("dumpThreads", "(Ljava/lang/String;)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID dumpThreads failed"); }
        const std::string dumpPath = (g_filesDir.empty() ? "/data/storage/el1/base/cache" : g_filesDir)
            + "/jvm_threads.log";
        jstring jPath = stdToJstring(je, dumpPath);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, jPath));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.dumpThreads threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : err("SpiderRunner.dumpThreads returned null"); }
        je->DeleteLocalRef(jPath);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 8) {
        // npeProbe(iterations)：隐式空检查探针，验证信号桥能否把 JIT 的 SIGSEGV 转成 NPE
        jmethodID mid = cachedMethod("npeProbe", "(Ljava/lang/String;)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID npeProbe failed"); }
        jstring jArg = stdToJstring(je, args[0]);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, jArg));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.npeProbe threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : err("SpiderRunner.npeProbe returned null"); }
        je->DeleteLocalRef(jArg);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 9) {
        // utf8Probe：验证 stdToJstring 的 MUTF-8 转换（emoji / 增补平面字符）
        jmethodID mid = cachedMethod("utf8Probe", "(Ljava/lang/String;)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID utf8Probe failed"); }
        jstring jArg = stdToJstring(je, args[0]);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, jArg));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.utf8Probe threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : err("SpiderRunner.utf8Probe returned null"); }
        je->DeleteLocalRef(jArg);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else if (kind == 4) {
        // callProxy(jarPath, paramsJson)：代理/HLS 请求不再阻塞 ArkTS 事件循环
        jmethodID mid = cachedMethod("callProxy", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID callProxy failed"); }
        jstring jJar = stdToJstring(je, args[0]);
        jstring jParams = stdToJstring(je, args[1]);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, jJar, jParams));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.callProxy threw exception", je)); }
        else { out = res != nullptr ? jstringToStd(je, res) : "null"; }
        je->DeleteLocalRef(jJar); je->DeleteLocalRef(jParams);
        if (res != nullptr) je->DeleteLocalRef(res);
    } else {
        jmethodID mid = cachedMethod("convert", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
        if (mid == nullptr) { je->ExceptionClear(); if (localClass) je->DeleteLocalRef(runner); return err("GetStaticMethodID convert failed"); }
        jstring a0 = stdToJstring(je, args[0]); jstring a1 = stdToJstring(je, args[1]);
        jstring res = static_cast<jstring>(je->CallStaticObjectMethod(runner, mid, a0, a1));
        if (je->ExceptionCheck()) { out = err(withJniDetail("SpiderRunner.convert threw exception", je)); }
        else { out = jstringToStd(je, res); }
        je->DeleteLocalRef(a0); je->DeleteLocalRef(a1);
        if (res != nullptr) je->DeleteLocalRef(res);
    }
    if (localClass) je->DeleteLocalRef(runner);
    return out;
}

static void jvmAsyncWork(JvmAsyncJob *job) {
    // RAII 闸门：确保任何 return 路径都自动释放；JVM 销毁期间新调用会被拒绝。
    InvocationGate::Use gateUse(g_jvmGate);
    if (!gateUse) {
        job->result = err("JVM 正在停止或尚未就绪");
        return;
    }
    if (g_jvm.load(std::memory_order_acquire) == nullptr) {
        job->result = err("JVM not started, call jreStart first");
        return;
    }
    // 限制同时在跑的 JNI 调用；等待期间已持有 gate，jreStop 会拒绝销毁，不会悬空。
    // 例外：kind=7 线程栈转储是超时诊断，即使所有 JNI 槽位都被卡死也必须能进 JVM 抓栈。
    const bool useLimiter = (job->kind != 7);
    if (useLimiter) {
        if (!g_jniCallLimiter.acquire()) {
            job->result = err("JVM 调用排队超时(6s)，请稍后重试");
            return;
        }
    }
    struct LimitRelease {
        bool active;
        explicit LimitRelease(bool a) : active(a) {}
        ~LimitRelease() { if (active) g_jniCallLimiter.release(); }
    } limiterRelease(useLimiter);
    // worker 线程按线程缓存 JNIEnv（首次 Attach，线程退出时由 JniEnvHolder 析构 Detach），
    // 避免每个 async job 都 AttachCurrentThread/DetachCurrentThread。
    JNIEnv *je = getJniEnv();
    if (je == nullptr) {
        job->result = err("AttachCurrentThread failed");
        return;
    }
    JniLocalFrame frame(je, 64);
    job->result = jvmAsyncInvoke(je, job->kind, job->args);
}

/** JS 主线程回调：把 native 线程的结果 resolve 回 ArkTS Promise */
static void jvmTsfnCallJs(napi_env env, napi_value js_callback, void *context, void *data) {
    (void)js_callback; (void)context;
    std::unique_ptr<JvmAsyncJobPtr> holder(static_cast<JvmAsyncJobPtr *>(data));
    if (holder == nullptr || *holder == nullptr) return;
    const JvmAsyncJobPtr &job = *holder;
    napi_value v;
    if (napi_create_string_utf8(env, job->result.c_str(), job->result.size(), &v) == napi_ok) {
        napi_resolve_deferred(env, job->deferred, v);
    }
}

/** tsfn 销毁回调：释放 context 侧共享引用，保证 job 在任意路径都不泄漏 */
static void jvmTsfnFinalize(napi_env env, void *context, void *data) {
    (void)env; (void)data;
    delete static_cast<JvmAsyncJobPtr *>(context);
}

static napi_value jvmAsyncStart(napi_env env, napi_callback_info info, int kind, size_t nargs) {
    size_t argc = 7;
    napi_value args[7];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    napi_value promise;
    napi_deferred deferred = nullptr;
    napi_create_promise(env, &deferred, &promise);
    JvmAsyncJobPtr job = std::make_shared<JvmAsyncJob>();
    if (job == nullptr) {
        napi_value msg;
        napi_create_string_utf8(env, "alloc async job failed", NAPI_AUTO_LENGTH, &msg);
        napi_reject_deferred(env, deferred, msg);
        return promise;
    }
    job->deferred = deferred;
    job->kind = kind;
    for (size_t i = 0; i < nargs; i++) {
        job->args[i] = (i < argc) ? napiGetStr(env, args[i]) : std::string();
    }
    napi_value resName;
    napi_create_string_utf8(env, "jvmAsync", NAPI_AUTO_LENGTH, &resName);
    // initial_thread_count=1：native 线程执行完后调用 napi_release_threadsafe_function 归零
    napi_threadsafe_function tsfn = nullptr;
    if (napi_create_threadsafe_function(env, nullptr, nullptr, resName, 0, 1,
                                        new JvmAsyncJobPtr(job), jvmTsfnFinalize, nullptr,
                                        jvmTsfnCallJs, &tsfn) != napi_ok || tsfn == nullptr) {
        napi_value msg;
        napi_create_string_utf8(env, "create threadsafe function failed", NAPI_AUTO_LENGTH, &msg);
        napi_reject_deferred(env, deferred, msg);
        return promise;
    }
    job->tsfn = tsfn;
    try {
        // 独立 std::thread 执行 JNI，不占用 libuv/FFRT Qos worker；
        // JvmAsyncJobPtr 按值捕获，保证线程启动时 tsfn 与 deferred 仍有效。
        std::thread([job]() {
            jvmAsyncWork(job.get());
            // 即使 tsfn 已关闭（退出过程），finalize 仍会释放 context 侧引用
            JvmAsyncJobPtr *holder = new JvmAsyncJobPtr(job);
            if (napi_call_threadsafe_function(job->tsfn, holder, napi_tsfn_nonblocking) != napi_ok) {
                delete holder;
            }
            napi_release_threadsafe_function(job->tsfn, napi_tsfn_release);
        }).detach();
    } catch (...) {
        napi_value msg;
        napi_create_string_utf8(env, "start jvm worker thread failed", NAPI_AUTO_LENGTH, &msg);
        napi_reject_deferred(env, deferred, msg);
        napi_release_threadsafe_function(tsfn, napi_tsfn_release);
    }
    return promise;
}

napi_value CallAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 0, 6); }
napi_value CallJarAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 1, 7); }
napi_value ConvertAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 2, 2); }
napi_value GuardWarmupAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 3, 2); }
napi_value CallProxyAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 4, 2); }
napi_value SetPanCredentialsAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 5, 1); }
napi_value GetPanCredentialsAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 6, 0); }
napi_value DumpThreadsAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 7, 0); }
napi_value NpeProbeAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 8, 1); }
napi_value Utf8ProbeAsync(napi_env env, napi_callback_info info) { return jvmAsyncStart(env, info, 9, 1); }

/** 信号桥诊断计数（纯读取 native 原子量，不进 JVM、不加锁） */
napi_value SignalBridgeStats(napi_env env, napi_callback_info info) {
    (void)info;
    std::string s = "{\"ok\":true,\"active\":";
    s += g_signalBridgeActive.load(std::memory_order_acquire) ? "true" : "false";
    s += ",\"handler\":";
    s += (g_hotspotSignal != nullptr) ? "true" : "false";
    s += ",\"handled\":" + std::to_string(g_signalBridgeHandled.load(std::memory_order_relaxed));
    s += ",\"unhandled\":" + std::to_string(g_signalBridgeUnhandled.load(std::memory_order_relaxed));
    s += ",\"disabledHits\":" + std::to_string(g_signalBridgeDisabledHits.load(std::memory_order_relaxed));
    s += "}";
    return napiRet(env, s);
}

napi_value Version(napi_env env, napi_callback_info info) {
    napi_value out;
    napi_create_string_utf8(env, "jvm_napi/0.2.0", NAPI_AUTO_LENGTH, &out);
    return out;
}

/**
 * probeExecMem() —— 决定性诊断：能否 mmap 可写+可执行内存。
 * JVM 的 JIT 必需 RWX mmap；受限权限 ALLOW_WRITABLE_CODE_MEMORY 决定成败。
 * 返回 {"ok":true,...} = 权限真生效；{"ok":false,...} = 没授予（签名 ACL 问题）。
 */
napi_value ProbeExecMem(napi_env env, napi_callback_info info) {
    std::string detail;
    const bool ok = ProbeJitRwx(detail);
    const std::string ret = ok
        ? std::string("{\"ok\":true,\"msg\":\"mmap RWX OK\"}")
        : std::string("{\"ok\":false,\"error\":\"") + detail + "\"}";
    return napiRet(env, ret);
}

/**
 * probeJre() —— 探测 JRE 关键文件能否真实读取（modules 权限问题早暴露）。
 */
napi_value ProbeJre(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return napiRet(env, err("probeJre needs jreHome"));
    // getStr 是 JreStart 局部 lambda，这里单独取
    size_t len = 0;
    napi_get_value_string_utf8(env, args[0], nullptr, 0, &len);
    std::string jre(len + 1, '\0');
    napi_get_value_string_utf8(env, args[0], &jre[0], len + 1, &len);
    jre.resize(len);
    std::string ret = "{";
    // modules 读取 + magic 校验（jimage 文件头应为 "jimage\x01"）
    std::string mp = jre + "/lib/modules";
    FILE *f = fopen(mp.c_str(), "rb");
    if (!f) {
        ret += "\"modules\":\"OPEN_FAILED errno=" + std::to_string(errno) + "\",";
    } else {
        char magic[8] = {0};
        size_t n = fread(magic, 1, 8, f);
        fclose(f);
        ret += "\"modules\":\"OK magic=";
        for (size_t i = 0; i < n && i < 7; i++) ret += (magic[i] >= 32 && magic[i] < 127) ? std::string(1, magic[i]) : ".";
        ret += "\",";
    }
    // libjvm.so 读取
    std::string jp = jre + "/lib/server/libjvm.so";
    FILE *jf = fopen(jp.c_str(), "rb");
    ret += std::string("\"libjvm\":\"") + (jf ? "OK" : "OPEN_FAILED") + "\"}";
    if (jf) fclose(jf);
    return napiRet(env, ret);
}

/**
 * diagSoList() —— 列出进程已加载的 .so（确认 libjvm 及依赖是否加载）。
 */
static int soCollector(struct dl_phdr_info *info, size_t, void *data) {
    std::string *out = static_cast<std::string *>(data);
    const char *n = info->dlpi_name;
    if (n && n[0] &&
        (strstr(n, "jvm") || strstr(n, "cxxabi") || strstr(n, "jimage") ||
         strstr(n, "jli") || strstr(n, "c++_shared"))) {
        *out += std::string(n) + " | ";
    }
    return 0;
}
napi_value DiagSoList(napi_env env, napi_callback_info info) {
    std::string sos;
    dl_iterate_phdr(soCollector, &sos);
    // 再用 RTLD_NOLOAD 精确探测关键 so（NULL=未加载）
    const char *keys[] = {"libjvm.so", "libcxxabi_shim.so", "libc++_shared.so",
                          "libjimage.so", "libjli.so"};
    std::string check;
    for (const char *k : keys) {
        void *h = dlopen(k, RTLD_NOLOAD | RTLD_LAZY);
        check += std::string(k) + "=" + (h ? "LOADED" : "NOT_LOADED") + " ";
        if (h) dlclose(h);
    }
    return napiRet(env, "{\"ok\":true,\"jvm_so\":\"" + sos +
        "\",\"check\":\"" + check + "\"}");
}

/**
 * readCrashLog() —— 读 JVM hs_err 崩溃日志（前 4000 字符）。
 */
napi_value ReadCrashLog(napi_env env, napi_callback_info info) {
    std::string base = (g_filesDir.empty() ? "/data/storage/el1/base/cache" : g_filesDir);
    // 优先读 vfprintf 钩子日志（JVM fatal error 真实原因，崩溃前同步落盘）
    std::string path = base + "/jvm_vfprintf.log";
    FILE *f = fopen(path.c_str(), "r");
    if (f == nullptr) { path = base + "/jvm_boot.log"; f = fopen(path.c_str(), "r"); }
    std::string ret;
    if (f == nullptr) {
        ret = "{\"ok\":false,\"error\":\"no jvm_vfprintf/jvm_boot log at " + path + "\"}";
    } else {
        char buf[4096];
        size_t n = fread(buf, 1, sizeof(buf) - 1, f);
        buf[n] = '\0';
        fclose(f);
        // 转成 JSON 字符串（转义换行/引号）
        std::string esc;
        for (size_t i = 0; i < n; i++) {
            char c = buf[i];
            if (c == '\n') esc += "\\n";
            else if (c == '"') esc += "\\\"";
            else if (c == '\\') esc += "\\\\";
            else esc += c;
        }
        ret = "{\"ok\":true,\"log\":\"" + esc + "\"}";
    }
    return napiRet(env, ret);
}

static napi_value CallProxy(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string ret;
    if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("callProxy", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                g_env->DeleteLocalRef(runner);
                ret = err("GetStaticMethodID callProxy failed");
            } else {
                std::string jarPath = argc > 0 ? napiGetStr(env, args[0]) : std::string("");
                std::string params = argc > 1 ? napiGetStr(env, args[1]) : std::string("{}");
                jstring jJar = stdToJstring(g_env, jarPath);
                jstring jParams = stdToJstring(g_env, params);
                jstring res = static_cast<jstring>(g_env->CallStaticObjectMethod(runner, mid, jJar, jParams));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.callProxy threw exception", g_env));
                } else {
                    ret = jstringToStd(g_env, res);
                }
                if (res != nullptr) g_env->DeleteLocalRef(res);
                if (jJar != nullptr) g_env->DeleteLocalRef(jJar);
                if (jParams != nullptr) g_env->DeleteLocalRef(jParams);
                g_env->DeleteLocalRef(runner);
            }
        }
    }
    return napiRet(env, ret);
}

static napi_value SetPanCredentials(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string ret;
    if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("setPanCredentials", "(Ljava/lang/String;)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                g_env->DeleteLocalRef(runner);
                ret = err("GetStaticMethodID setPanCredentials failed");
            } else {
                std::string input = argc > 0 ? napiGetStr(env, args[0]) : std::string("{}");
                jstring jInput = stdToJstring(g_env, input);
                jstring res = static_cast<jstring>(g_env->CallStaticObjectMethod(runner, mid, jInput));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.setPanCredentials threw exception", g_env));
                } else {
                    ret = jstringToStd(g_env, res);
                }
                if (res != nullptr) g_env->DeleteLocalRef(res);
                g_env->DeleteLocalRef(jInput);
                g_env->DeleteLocalRef(runner);
            }
        }
    }
    return napiRet(env, ret);
}

/**
 * fixJarUtf8(jarPath) —— 修复 dex2jar 产物 class 常量池 UTF8 错位（Go / Java 转换链路通用）。
 */
static napi_value FixJarUtf8Napi(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string ret;
    if (argc < 1 || argv[0] == nullptr) {
        ret = err("need jarPath");
    } else if (g_jvm.load(std::memory_order_acquire) == nullptr || g_env == nullptr) {
        ret = err("JVM not started, call jreStart first");
    } else {
        jclass runner = g_env->FindClass("SpiderRunner");
        if (runner == nullptr) {
            g_env->ExceptionClear();
            ret = err("FindClass SpiderRunner failed");
        } else {
            jmethodID mid = cachedMethod("fixJarUtf8", "(Ljava/lang/String;)Ljava/lang/String;");
            if (mid == nullptr) {
                g_env->ExceptionClear();
                ret = err("GetStaticMethodID fixJarUtf8 failed");
            } else {
                jstring jJar = stdToJstring(g_env, napiGetStr(env, argv[0]));
                jstring result = static_cast<jstring>(g_env->CallStaticObjectMethod(runner, mid, jJar));
                if (g_env->ExceptionCheck()) {
                    ret = err(withJniDetail("SpiderRunner.fixJarUtf8 threw exception", g_env));
                } else {
                    ret = jstringToStd(g_env, result);
                }
                g_env->DeleteLocalRef(jJar);
                if (result != nullptr) g_env->DeleteLocalRef(result);
            }
            g_env->DeleteLocalRef(runner);
        }
    }
    return napiRet(env, ret);
}

static napi_value ConvertDexToJarNapi(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_value out;
    if (argc < 2 || argv[0] == nullptr || argv[1] == nullptr) {
        napi_create_string_utf8(env, "{\"ok\":false,\"error\":\"need src,dst\"}", NAPI_AUTO_LENGTH, &out);
        return out;
    }
    char src[4096] = {0};
    char dst[4096] = {0};
    size_t len = 0;
    napi_get_value_string_utf8(env, argv[0], src, sizeof(src), &len);
    napi_get_value_string_utf8(env, argv[1], dst, sizeof(dst), &len);
    char *p = ConvertDexToJar(src, dst);
    if (p != nullptr) {
        napi_create_string_utf8(env, p, NAPI_AUTO_LENGTH, &out);
        FreeString(p);
    } else {
        napi_create_string_utf8(env, "{\"ok\":false,\"error\":\"native returned null\"}", NAPI_AUTO_LENGTH, &out);
    }
    return out;
}

/** jreStopAsync —— 切到 Node 猫源时销毁 JVM（真正异步，DestroyJavaVM 不阻塞 JS 线程）。
 * 生命周期要求：
 *  1) 先 close 调用闸门，拒绝新 JNI 调用进入；
 *  2) 仍有在途调用则 reopen 并返回 false（保持 JVM 存活）；
 *  3) 当前（创建 JVM 的）线程只做 DetachCurrentThread；DestroyJavaVM 在独立 std::thread
 *     里通过 AttachCurrentThreadAsDaemon 执行，结果用 tsfn 回传；
 *  4) 正常销毁后可重新创建（Node→TVBox 切换）；fatal 失败则锁定需重启应用。 */
struct JvmStopJob {
    JavaVM *vm = nullptr;
    bool ok = false;
    napi_deferred deferred = nullptr;
    napi_threadsafe_function tsfn = nullptr;
};
using JvmStopJobPtr = std::shared_ptr<JvmStopJob>;

static void jvmStopTsfnCallJs(napi_env env, napi_value js_callback, void *context, void *data) {
    (void)js_callback; (void)context;
    std::unique_ptr<JvmStopJobPtr> holder(static_cast<JvmStopJobPtr *>(data));
    if (holder == nullptr || *holder == nullptr) return;
    const JvmStopJobPtr &job = *holder;
    napi_value out;
    if (napi_get_boolean(env, job->ok, &out) == napi_ok) {
        napi_resolve_deferred(env, job->deferred, out);
    }
}

static void jvmStopTsfnFinalize(napi_env env, void *context, void *data) {
    (void)env; (void)data;
    delete static_cast<JvmStopJobPtr *>(context);
}

static napi_value JreStopAsync(napi_env env, napi_callback_info info) {
    (void)info;
    napi_value promise;
    napi_deferred deferred = nullptr;
    if (napi_create_promise(env, &deferred, &promise) != napi_ok) { return nullptr; }

    JvmStopJobPtr job = std::make_shared<JvmStopJob>();
    job->deferred = deferred;
    napi_value resName;
    napi_create_string_utf8(env, "jvmStop", NAPI_AUTO_LENGTH, &resName);
    napi_threadsafe_function tsfn = nullptr;
    if (napi_create_threadsafe_function(env, nullptr, nullptr, resName, 0, 1,
                                        new JvmStopJobPtr(job), jvmStopTsfnFinalize, nullptr,
                                        jvmStopTsfnCallJs, &tsfn) != napi_ok || tsfn == nullptr) {
        napi_value out; napi_get_boolean(env, false, &out);
        napi_resolve_deferred(env, deferred, out);
        return promise;
    }
    job->tsfn = tsfn;

    auto finishEarly = [&](bool value) -> napi_value {
        napi_value out; napi_get_boolean(env, value, &out);
        napi_resolve_deferred(env, deferred, out);
        napi_release_threadsafe_function(tsfn, napi_tsfn_release);
        return promise;
    };

    JavaVM *vm = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_jvmStartMutex);
        vm = g_jvm.load(std::memory_order_acquire);
        if (vm == nullptr || g_jvmRuntimeState.load(std::memory_order_acquire) != JVM_READY) {
            return finishEarly(false);
        }
        if (!g_jvmCreatorValid || !pthread_equal(pthread_self(), g_jvmCreatorThread)) {
            vmLogWrite("[jvm] jreStop rejected: must be called on JVM creator thread");
            return finishEarly(false);
        }
        g_jvmGate.close();
        if (!g_jvmGate.idle()) {
            g_jvmGate.reopen();
            vmLogWrite("[jvm] jreStop rejected: in-flight JNI ops active");
            return finishEarly(false);
        }
        g_jvmRuntimeState.store(JVM_STOPPING, std::memory_order_release);
        JNIEnv *jniEnv = getJniEnv();
        if (jniEnv != nullptr && g_runnerClass != nullptr) {
            jniEnv->DeleteGlobalRef(g_runnerClass);
        }
        g_runnerClass = nullptr;
        {
            std::lock_guard<std::mutex> mlk(g_methodCacheMutex);
            g_methodCache.clear();
        }
        g_methodGen = 0;
        g_bootEnv = nullptr;
        g_jvm.store(nullptr, std::memory_order_release);
        g_jvmGen.fetch_add(1, std::memory_order_release);
        // 销毁前先停用信号桥：DestroyJavaVM 之后 HotSpot 内部状态已失效，绝不能再转发信号
        DisableJvmSignalBridge();
        // 当前线程是 JVM 创建线程，必须先 detach；真正的 DestroyJavaVM 交给独立线程
        const jint detached = vm->DetachCurrentThread();
        t_jniEnv.env = nullptr;
        t_jniEnv.owner = nullptr;
        t_jniEnv.gen = 0;
        if (detached != JNI_OK) {
            g_jvmRuntimeState.store(JVM_LOCKED, std::memory_order_release);
            vmLogWrite("[jvm] DetachCurrentThread failed before destroy");
            return finishEarly(false);
        }
        job->vm = vm;
    }

    if (job->vm == nullptr) {
        return finishEarly(false);
    }
    try {
        std::thread([job]() {
            bool ok = false;
            {
                std::lock_guard<std::mutex> lk(g_jvmStartMutex);
                if (g_jvmRuntimeState.load(std::memory_order_acquire) == JVM_STOPPING && job->vm != nullptr) {
                    JNIEnv *wenv = nullptr;
                    if (job->vm->AttachCurrentThreadAsDaemon(
                            reinterpret_cast<void **>(&wenv), nullptr) == JNI_OK) {
                        const jint rc = job->vm->DestroyJavaVM();
                        ok = (rc == JNI_OK);
                    }
                    g_jvmRuntimeState.store(ok ? JVM_FRESH : JVM_LOCKED, std::memory_order_release);
                    if (ok) g_jvmCreatorValid = false;
                    vmLogWrite(ok ? "[jvm] destroyed for Node switch" : "[jvm] DestroyJavaVM failed");
                }
            }
            job->ok = ok;
            JvmStopJobPtr *holder = new JvmStopJobPtr(job);
            if (napi_call_threadsafe_function(job->tsfn, holder, napi_tsfn_nonblocking) != napi_ok) {
                delete holder;
            }
            napi_release_threadsafe_function(job->tsfn, napi_tsfn_release);
        }).detach();
    } catch (...) {
        g_jvmRuntimeState.store(JVM_LOCKED, std::memory_order_release);
        vmLogWrite("[jvm] start stop worker thread failed");
        return finishEarly(false);
    }
    return promise;
}

/** 采集 JVM 运行时统计（堆/线程/加载类/缓存大小）。 */
static napi_value JvmStats(napi_env env, napi_callback_info info) {
    (void)info;
    InvocationGate::Use gateUse(g_jvmGate);
    if (!gateUse || g_jvm.load(std::memory_order_acquire) == nullptr) {
        return napiRet(env, "{\"ok\":false,\"error\":\"JVM not started\"}");
    }
    JNIEnv *je = getJniEnv();
    if (je == nullptr) return napiRet(env, err("AttachCurrentThread failed"));
    jmethodID mid = cachedMethod("stats", "()Ljava/lang/String;");
    if (mid == nullptr) {
        je->ExceptionClear();
        return napiRet(env, err("GetStaticMethodID stats failed"));
    }
    jstring res = static_cast<jstring>(je->CallStaticObjectMethod(g_runnerClass, mid));
    std::string ret;
    if (je->ExceptionCheck()) {
        ret = err(withJniDetail("SpiderRunner.stats threw exception", je));
    } else if (res != nullptr) {
        ret = jstringToStd(je, res);
    } else {
        ret = err("SpiderRunner.stats returned null");
    }
    if (res != nullptr) je->DeleteLocalRef(res);
    return napiRet(env, ret);
}

/** 运行期内存压力时释放部分 Java 缓存（spider/method）；不关闭在途 ClassLoader。 */
static napi_value TrimJvmCaches(napi_env env, napi_callback_info info) {
    (void)info;
    InvocationGate::Use gateUse(g_jvmGate);
    if (!gateUse || g_jvm.load(std::memory_order_acquire) == nullptr) {
        return napiRet(env, "{\"ok\":true,\"skipped\":true}");
    }
    JNIEnv *je = getJniEnv();
    if (je == nullptr) return napiRet(env, err("AttachCurrentThread failed"));
    jmethodID mid = cachedMethod("trimRuntimeCaches", "()Ljava/lang/String;");
    if (mid == nullptr) {
        je->ExceptionClear();
        return napiRet(env, err("GetStaticMethodID trimRuntimeCaches failed"));
    }
    jstring res = static_cast<jstring>(je->CallStaticObjectMethod(g_runnerClass, mid));
    std::string ret;
    if (je->ExceptionCheck()) {
        ret = err(withJniDetail("SpiderRunner.trimRuntimeCaches threw exception", je));
    } else if (res != nullptr) {
        ret = jstringToStd(je, res);
    } else {
        ret = err("SpiderRunner.trimRuntimeCaches returned null");
    }
    if (res != nullptr) je->DeleteLocalRef(res);
    return napiRet(env, ret);
}

/** 配置切换后释放 Java 侧 SpiderRunner 缓存（spider/loader/method/warmed）。 */
static napi_value ResetSpiderCaches(napi_env env, napi_callback_info info) {
    (void)info;
    std::string ret = "{\"ok\":true}";
    InvocationGate::Use gateUse(g_jvmGate);
    if (!gateUse || g_jvm.load(std::memory_order_acquire) == nullptr) {
        ret = "{\"ok\":true,\"skipped\":true}";
        return napiRet(env, ret);
    }
    JNIEnv *je = getJniEnv();
    if (je == nullptr) {
        return napiRet(env, err("AttachCurrentThread failed"));
    }
    jmethodID mid = cachedMethod("resetRuntimeCaches", "()Ljava/lang/String;");
    if (mid == nullptr) {
        je->ExceptionClear();
        return napiRet(env, err("GetStaticMethodID resetRuntimeCaches failed"));
    }
    jstring res = static_cast<jstring>(je->CallStaticObjectMethod(g_runnerClass, mid));
    if (je->ExceptionCheck()) {
        ret = err(withJniDetail("SpiderRunner.resetRuntimeCaches threw exception", je));
    } else {
        ret = jstringToStd(je, res);
    }
    if (res != nullptr) je->DeleteLocalRef(res);
    return napiRet(env, ret);
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"jreStart", nullptr, JreStart, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"jreStopAsync", nullptr, JreStopAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resetSpiderCaches", nullptr, ResetSpiderCaches, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"jvmStats", nullptr, JvmStats, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"trimJvmCaches", nullptr, TrimJvmCaches, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"call", nullptr, Call, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"convert", nullptr, Convert, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"callJar", nullptr, CallJar, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"guardWarmup", nullptr, GuardWarmup, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPanCredentials", nullptr, SetPanCredentials, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPanCredentialsAsync", nullptr, SetPanCredentialsAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getPanCredentialsAsync", nullptr, GetPanCredentialsAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"dumpThreadsAsync", nullptr, DumpThreadsAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"npeProbeAsync", nullptr, NpeProbeAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"utf8ProbeAsync", nullptr, Utf8ProbeAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"signalBridgeStats", nullptr, SignalBridgeStats, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"callProxy", nullptr, CallProxy, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"callAsync", nullptr, CallAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"callJarAsync", nullptr, CallJarAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"convertAsync", nullptr, ConvertAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"guardWarmupAsync", nullptr, GuardWarmupAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"callProxyAsync", nullptr, CallProxyAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"convertDexToJar", nullptr, ConvertDexToJarNapi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"fixJarUtf8", nullptr, FixJarUtf8Napi, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"probeExecMem", nullptr, ProbeExecMem, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"readCrashLog", nullptr, ReadCrashLog, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"diagSoList", nullptr, DiagSoList, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"probeJre", nullptr, ProbeJre, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

} // namespace

extern "C" __attribute__((visibility("default"))) napi_value
napi_module_register_harmony(napi_env env, napi_value exports) {
    return Init(env, exports);
}

static napi_module jvmModule = {
    1, 0, "libjvm_napi.so", Init, "libjvm_napi.so", nullptr,
    {nullptr, nullptr, nullptr, nullptr}
};

extern "C" __attribute__((constructor)) void RegisterJvmModule() {
    napi_module_register(&jvmModule);
}
