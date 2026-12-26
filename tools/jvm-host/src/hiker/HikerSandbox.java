package hiker;

import org.mozilla.javascript.Context;
import org.mozilla.javascript.ContextFactory;
import org.mozilla.javascript.RhinoException;
import org.mozilla.javascript.Scriptable;
import org.mozilla.javascript.ScriptableObject;

import java.util.concurrent.atomic.AtomicInteger;

/**
 * C1: Rhino 安全执行沙箱。
 *
 * 硬约束（D3）：
 * - 严格 ClassShutter 白名单：禁止 java.* / javax.* / sun.* / jdk.* 任意类、
 *   反射、Runtime、ProcessBuilder、System、Thread、ClassLoader、File；
 * - 不注入 javaContext / javaLoader，禁用 loadJavaClass；
 * - 指令数上限 + 看门狗线程中断，防止死循环杀 JVM；
 * - RhinoException 转结构化错误，绝不向外抛 unchecked 异常。
 */
public class HikerSandbox {
    public static final int DEFAULT_TIMEOUT_MS = 10000;
    /**
     * 指令数上限（可由 -Dhiker.maxInstructions 覆盖）。
     * 默认 600M：大型内置库规则（如红果剧场 main 库首页）在解释模式下单次需 >200M，
     * 结合看门狗超时仍能终止死循环；需要更快熔断时可下调该值。
     */
    private static final long MAX_INSTRUCTIONS = Long.getLong("hiker.maxInstructions", 600_000_000L);
    private static final ThreadLocal<Long> INSTRUCTIONS = new ThreadLocal<Long>();

    /** D3 严格白名单：仅放行自身 hiker.* 包装类；Rhino 内部原生对象由引擎自身创建，不通过类名暴露给脚本 */
    private static final String[] ALLOWED_PREFIXES = {
        "hiker."
    };

    private static final ContextFactory FACTORY = new ContextFactory() {
        @Override
        protected boolean hasFeature(Context cx, int featureIndex) {
            if (featureIndex == Context.FEATURE_STRICT_VARS) return false;
            return super.hasFeature(cx, featureIndex);
        }

        @Override
        protected void observeInstructionCount(Context cx, int instructionCount) {
            // 看门狗触发 owner.interrupt() 后，Rhino 解释循环不会主动响应中断，
            // 否则需等待 MAX_INSTRUCTIONS 才退出（实测 2~12s）；此处主动检查并快速熔断。
            if (Thread.currentThread().isInterrupted()) {
                throw new RuntimeException("hiker script timeout");
            }
            Long prev = INSTRUCTIONS.get();
            long used = (prev == null ? 0L : prev.longValue()) + instructionCount;
            INSTRUCTIONS.set(Long.valueOf(used));
            if (used > MAX_INSTRUCTIONS) {
                throw new RuntimeException("hiker script instruction limit exceeded");
            }
        }
    };

    /** 严格白名单 ClassShutter：默认全拒绝 */
    public static final class WhitelistShutter implements org.mozilla.javascript.ClassShutter {
        @Override
        public boolean visibleToScripts(String fullClassName) {
            if (fullClassName == null) return false;
            for (String p : ALLOWED_PREFIXES) {
                if (fullClassName.startsWith(p)) return true;
            }
            return false;
        }
    }

    public interface EvalBody {
        Object run(Context cx, Scriptable standardScope) throws Exception;
    }

    /** 在沙箱中执行一段 JS；scope 传 null 则用新建的标准全局对象 */
    public static Object eval(String script, String sourceName, Scriptable scope, int timeoutMs) {
        return runInContext((cx, std) -> cx.evaluateString(scope != null ? scope : std,
            script, sourceName, 1, null), timeoutMs);
    }

    public static Object runInContext(EvalBody body, int timeoutMs) {
        final Context cx = FACTORY.enter();
        final Thread owner = Thread.currentThread();
        final Long prevInstructions = INSTRUCTIONS.get();
        final boolean nested = prevInstructions != null;
        final AtomicInteger timedOut = new AtomicInteger(0);
        Thread watchdog = null;
        try {
            cx.setOptimizationLevel(-1);
            cx.setLanguageVersion(200);
            // 嵌套 eval（如 parseLazyRule 内部再起 HikerRuntime）沿用外层沙箱配置，
            // 否则 Rhino 会抛 "Cannot overwrite existing ClassShutter object"
            if (!nested) cx.setClassShutter(new WhitelistShutter());
            cx.setGenerateObserverCount(true);
            cx.setInstructionObserverThreshold(10000);
            if (!nested) INSTRUCTIONS.set(Long.valueOf(0L));
            ScriptableObject global = null;
            Object builtin = cx.initStandardObjects();
            if (builtin instanceof ScriptableObject) global = (ScriptableObject) builtin;
            // 移除脚本直接触碰宿主类的通道
            if (global != null) {
                safeDelete(global, "Packages");
                safeDelete(global, "java");
                safeDelete(global, "javax");
            }
            final int t = timeoutMs > 0 ? timeoutMs : DEFAULT_TIMEOUT_MS;
            if (!nested) {
                watchdog = new Thread(() -> {
                    try {
                        Thread.sleep(t);
                        timedOut.set(1);
                        owner.interrupt();
                    } catch (InterruptedException ignored) {
                    }
                }, "hiker-rhino-watchdog");
                watchdog.setDaemon(true);
                watchdog.start();
            }
            Object result;
            try {
                result = body.run(cx, global);
            } catch (RhinoException e) {
                if (!nested && timedOut.get() != 0) {
                    throw new IllegalStateException("hiker script timeout " + t + "ms");
                }
                if (isInstructionLimit(e)) {
                    throw new IllegalStateException("hiker script instruction limit exceeded");
                }
                throw new IllegalStateException("hiker script error: " + e.details());
            } catch (InterruptedException e) {
                owner.interrupt();
                throw new IllegalStateException("hiker script timeout " + t + "ms");
            } catch (Exception e) {
                if (e instanceof IllegalStateException) throw (IllegalStateException) e;
                if (timedOut.get() != 0) throw new IllegalStateException("hiker script timeout " + t + "ms");
                throw new IllegalStateException("hiker script error: " + e.getMessage(), e);
            }
            if (!nested && timedOut.get() != 0) throw new IllegalStateException("hiker script timeout " + t + "ms");
            return result;
        } finally {
            if (watchdog != null) watchdog.interrupt();
            if (!nested) {
                INSTRUCTIONS.remove();
                Thread.interrupted(); // 清掉中断标记，避免污染调用线程
            }
            Context.exit();
        }
    }

    private static boolean isInstructionLimit(Throwable e) {
        for (Throwable t = e; t != null; t = t.getCause()) {
            String msg = t.getMessage();
            if (msg != null && msg.contains("instruction limit")) return true;
            if (t == t.getCause()) break;
        }
        return false;
    }

    private static void safeDelete(ScriptableObject scope, String name) {
        try {
            String key = name.startsWith(" ") ? name.substring(1) : name;
            if (scope.has(key, scope)) scope.delete(key);
        } catch (Exception ignored) {
        }
    }

    /** 供测试与诊断：验证白名单是否按预期拦截 */
    public static boolean isClassAllowed(String name) {
        return new WhitelistShutter().visibleToScripts(name);
    }
}
