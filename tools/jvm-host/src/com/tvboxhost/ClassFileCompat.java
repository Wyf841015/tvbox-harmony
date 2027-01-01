package com.tvboxhost;

import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.MethodVisitor;
import org.objectweb.asm.Opcodes;
import org.objectweb.asm.Type;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.lang.invoke.MethodType;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

/**
 * 修复 dex2jar（Go 原生 javajive / Java d2j）产出的 class 字节码在标准 JVM 上的兼容性问题。
 *
 * 症状：dex2jar 把 classes.dex 转成 Java 5（major 49）class，且把 dex 的 invoke-static
 * 一律写成 CONSTANT_Methodref。对「Java 8+ 接口静态方法」（如 java.util.Comparator.comparing）
 * JVM 要求必须用 CONSTANT_InterfaceMethodref 且 class 版本 >= 52，否则运行期报：
 *   java.lang.IncompatibleClassChangeError: Method 'java.util.Comparator
 *   java.util.Comparator.comparing(java.util.function.Function)' must be InterfaceMethodref constant
 *
 * 修复方式（不改变原 class 版本、不重算栈图，避免 49→52 触发 VerifyError 缺 StackMapTable）：
 *   1. 扫描 jar 内每个 class 的常量池，找出指向「接口静态方法」的 Methodref 目标；
 *   2. 在 jar 内生成一个 version 52 的桥接类（com/tvboxhost/gen/IfStaticBridge），
 *      为每个目标生成唯一名字的静态方法，内部以 InterfaceMethodref + invokestatic 调用真接口方法；
 *   3. 用 ASM 把原 class 中的 invokestatic owner.name 改指桥接类同名签名静态方法
 *      （Methodref 指向普通 class 合法，version 49 原样保留）。
 *
 * 幂等：修过的 jar 内已有桥接类，再次调用直接返回 0 不再改写；结果按
 * path|length|mtime 缓存，避免转换后与加载时重复全量扫描。
 */
public final class ClassFileCompat {

    private static final String BRIDGE = "com/tvboxhost/gen/IfStaticBridge";
    private static final String BRIDGE_ENTRY = BRIDGE + ".class";
    private static final Map<String, Boolean> SEEN = new HashMap<String, Boolean>();

    private ClassFileCompat() {}

    /**
     * 就地对 jar 做字节码兼容修复（原子替换），返回被改写的 class 数；失败/无需修复返回 0。
     * 任何异常都吞掉，绝不影响正常加载。
     */
    public static synchronized int patchJar(String jarPath) {
        if (jarPath == null || jarPath.length() == 0) return 0;
        File src = new File(jarPath);
        if (!src.isFile() || src.length() <= 0) return 0;
        String stamp = stampOf(src);
        if (stamp == null || SEEN.containsKey(stamp)) return 0;
        try {
            int n = patchJarInternal(src);
            SEEN.put(stamp, Boolean.TRUE);
            // 改写后长度/mtime 变了：记录新 stamp，避免紧随其后的加载重复扫描
            String after = stampOf(src);
            if (after != null) SEEN.put(after, Boolean.TRUE);
            return n;
        } catch (Throwable t) {
            // 失败不影响加载：若后续同一文件不再变化则不再反复尝试
            SEEN.put(stamp, Boolean.TRUE);
            return 0;
        }
    }

    private static String stampOf(File f) {
        if (f == null || !f.isFile()) return null;
        return f.getAbsolutePath() + "|" + f.length() + "|" + f.lastModified();
    }

    private static int patchJarInternal(File src) throws Exception {
        // 读出 jar 内全部条目
        Map<String, byte[]> entries = new LinkedHashMap<String, byte[]>();
        List<String> classNames = new ArrayList<String>();
        try (ZipFile zin = new ZipFile(src)) {
            Enumeration<? extends ZipEntry> en = zin.entries();
            while (en.hasMoreElements()) {
                ZipEntry e = en.nextElement();
                if (e.isDirectory()) continue;
                byte[] data = readAll(zin.getInputStream(e));
                entries.put(e.getName(), data);
                if (e.getName().endsWith(".class")) classNames.add(e.getName());
            }
        }
        if (classNames.isEmpty() || entries.containsKey(BRIDGE_ENTRY)) return 0;

        // 第一遍：每个 class 中指向接口静态方法的 Methodref 目标（全局统一去重/排序）
        URLClassLoader refLoader = null;
        Map<String, Boolean> ifaceStaticCache = new HashMap<String, Boolean>();
        Map<String, List<String>> refsByClass = new LinkedHashMap<String, List<String>>();
        Set<String> allTargets = new TreeSet<String>();
        try {
            URL[] urls = new URL[]{src.toURI().toURL()};
            refLoader = new URLClassLoader(urls, ClassFileCompat.class.getClassLoader());
            for (String cn : classNames) {
                List<String> refs = interfaceStaticMethodrefs(entries.get(cn), refLoader, ifaceStaticCache);
                if (refs.isEmpty()) continue;
                refsByClass.put(cn, refs);
                allTargets.addAll(refs);
            }
        } finally {
            if (refLoader != null) { try { refLoader.close(); } catch (Throwable ignore) {} }
        }
        if (allTargets.isEmpty()) return 0;

        // 全局唯一桥接方法名：按 key 排序后分配 b0,b1,...，保证改写与生成桥接类使用同一份映射
        Map<String, String> bridgeNames = new LinkedHashMap<String, String>();
        int idx = 0;
        for (String target : allTargets) {
            bridgeNames.put(target, "b" + (idx++));
        }

        // 第二遍：改写所有命中的 class（仅替换 invokestatic 指令目标）
        Map<String, byte[]> rewritten = new LinkedHashMap<String, byte[]>();
        for (Map.Entry<String, List<String>> en : refsByClass.entrySet()) {
            byte[] out = rewriteClass(entries.get(en.getKey()), bridgeNames);
            if (out != null) rewritten.put(en.getKey(), out);
        }
        if (rewritten.isEmpty()) return 0;

        byte[] bridgeBytes = genBridge(bridgeNames);
        if (bridgeBytes == null) return 0;

        // 第三遍：写新 jar（改写后的 class + 追加桥接类），原子替换原 jar
        File tmp = new File(src.getAbsolutePath() + ".compat.tmp");
        try (ZipOutputStream zout = new ZipOutputStream(new FileOutputStream(tmp))) {
            for (Map.Entry<String, byte[]> en : entries.entrySet()) {
                String name = en.getKey();
                byte[] data = rewritten.containsKey(name) ? rewritten.get(name) : en.getValue();
                ZipEntry ne = new ZipEntry(name);
                ne.setMethod(ZipEntry.DEFLATED);
                zout.putNextEntry(ne);
                zout.write(data);
                zout.closeEntry();
            }
            ZipEntry be = new ZipEntry(BRIDGE_ENTRY);
            be.setMethod(ZipEntry.DEFLATED);
            zout.putNextEntry(be);
            zout.write(bridgeBytes);
            zout.closeEntry();
        } catch (Throwable t) {
            try { tmp.delete(); } catch (Throwable ignore) {}
            return 0;
        }
        try {
            java.nio.file.Files.move(tmp.toPath(), src.toPath(),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        } catch (Throwable t) {
            if (!src.delete() || !tmp.renameTo(src)) {
                try { tmp.delete(); } catch (Throwable ignore) {}
                return 0;
            }
        }
        return rewritten.size();
    }

    /** 列出 class 常量池中指向「接口静态方法」的 Methodref 目标 key（owner#name+desc） */
    private static List<String> interfaceStaticMethodrefs(byte[] d, ClassLoader loader,
                                                         Map<String, Boolean> cache) {
        List<String> out = new ArrayList<String>();
        String[] keys = methodrefTargets(d);
        if (keys == null) return out;
        for (String ownerAndMember : keys) {
            if (ownerAndMember == null) continue;
            Boolean hit = cache.get(ownerAndMember);
            if (hit == null) {
                int h = ownerAndMember.indexOf('#');
                int paren = ownerAndMember.indexOf('(', h + 1);
                String owner = ownerAndMember.substring(0, h);
                String name = ownerAndMember.substring(h + 1, paren);
                String desc = ownerAndMember.substring(paren);
                hit = Boolean.valueOf(isInterfaceStatic(owner, name, desc, loader));
                cache.put(ownerAndMember, hit);
            }
            if (hit.booleanValue() && !out.contains(ownerAndMember)) out.add(ownerAndMember);
        }
        return out;
    }

    /** 解析常量池，返回所有 CONSTANT_Methodref 的 owner#name+desc；解析失败返回 null */
    private static String[] methodrefTargets(byte[] d) {
        if (d == null || d.length < 10) return null;
        if ((d[0] & 0xff) != 0xca || (d[1] & 0xff) != 0xfe
            || (d[2] & 0xff) != 0xba || (d[3] & 0xff) != 0xbe) return null;
        int count = u2(d, 8);
        int p = 10;
        int[] tags = new int[count];
        int[] a = new int[count];
        int[] b = new int[count];
        String[] utf8 = new String[count];
        int i = 1;
        while (i < count) {
            if (p >= d.length) return null;
            int tag = d[p] & 0xff;
            tags[i] = tag;
            p++;
            switch (tag) {
                case 1: {
                    if (p + 2 > d.length) return null;
                    int n = u2(d, p);
                    p += 2;
                    if (p + n > d.length) return null;
                    utf8[i] = new String(d, p, n, StandardCharsets.UTF_8);
                    p += n;
                    break;
                }
                case 3: case 4: p += 4; break;
                case 5: case 6: p += 8; i++; break;
                case 7: case 8: case 16: case 19: case 20:
                    if (p + 2 > d.length) return null;
                    a[i] = u2(d, p); p += 2; break;
                case 9: case 10: case 11: case 12: case 17: case 18:
                    if (p + 4 > d.length) return null;
                    a[i] = u2(d, p); b[i] = u2(d, p + 2); p += 4; break;
                case 15:
                    if (p + 3 > d.length) return null;
                    a[i] = d[p] & 0xff; b[i] = u2(d, p + 1); p += 3; break;
                default:
                    return null;
            }
            i++;
        }
        List<String> out = new ArrayList<String>();
        for (i = 1; i < count; i++) {
            if (tags[i] != 10) continue; // CONSTANT_Methodref
            int ci = a[i];
            int nti = b[i];
            if (ci <= 0 || ci >= count || tags[ci] != 7) continue;
            if (nti <= 0 || nti >= count || tags[nti] != 12) continue;
            int nameIdx = a[nti];
            int descIdx = b[nti];
            int ownerIdx = a[ci];
            if (ownerIdx <= 0 || ownerIdx >= count || tags[ownerIdx] != 1) continue;
            if (nameIdx <= 0 || nameIdx >= count || tags[nameIdx] != 1) continue;
            if (descIdx <= 0 || descIdx >= count || tags[descIdx] != 1) continue;
            String owner = utf8[ownerIdx];
            String name = utf8[nameIdx];
            String desc = utf8[descIdx];
            if (owner == null || name == null || desc == null) continue;
            if (owner.startsWith("[")) continue;
            out.add(owner + "#" + name + desc);
        }
        return out.toArray(new String[0]);
    }

    private static boolean isInterfaceStatic(String owner, String name, String desc, ClassLoader loader) {
        try {
            Class<?> c = Class.forName(owner.replace('/', '.'), false, loader);
            if (!c.isInterface()) return false;
            for (Method m : c.getDeclaredMethods()) {
                if (!m.getName().equals(name) || !Modifier.isStatic(m.getModifiers())) continue;
                if (descriptorOf(m).equals(desc)) return true;
            }
            for (Method m : c.getMethods()) {
                if (!m.getName().equals(name) || !Modifier.isStatic(m.getModifiers())) continue;
                if (descriptorOf(m).equals(desc)) return true;
            }
        } catch (Throwable ignore) {
            // 无法解析的类（非 JDK / 缺依赖）保守跳过
        }
        return false;
    }

    private static String descriptorOf(Method m) {
        try {
            return MethodType.methodType(m.getReturnType(), m.getParameterTypes()).toMethodDescriptorString();
        } catch (Throwable t) {
            return "";
        }
    }

    /**
     * 用 ASM 把 class 中指向接口静态方法的 invokestatic 改指桥接类同名签名静态方法。
     * 仅当实际改写了至少一条指令时返回新字节码，否则返回 null。
     */
    private static byte[] rewriteClass(byte[] bytes, final Map<String, String> bridgeNames) {
        try {
            ClassReader cr = new ClassReader(bytes);
            final boolean[] changed = new boolean[]{false};
            ClassWriter cw = new ClassWriter(0);
            cr.accept(new ClassVisitor(Opcodes.ASM9, cw) {
                @Override
                public MethodVisitor visitMethod(int access, String name, String descriptor,
                                                 String signature, String[] exceptions) {
                    MethodVisitor mv = super.visitMethod(access, name, descriptor, signature, exceptions);
                    if (mv == null) return null;
                    return new MethodVisitor(Opcodes.ASM9, mv) {
                        @Override
                        public void visitMethodInsn(int opcode, String owner, String mname,
                                                    String mdesc, boolean itf) {
                            if (opcode == Opcodes.INVOKESTATIC && !itf) {
                                String key = owner + "#" + mname + mdesc;
                                String bn = bridgeNames.get(key);
                                if (bn != null) {
                                    changed[0] = true;
                                    super.visitMethodInsn(Opcodes.INVOKESTATIC, BRIDGE, bn, mdesc, false);
                                    return;
                                }
                            }
                            super.visitMethodInsn(opcode, owner, mname, mdesc, itf);
                        }
                    };
                }
            }, 0);
            return changed[0] ? cw.toByteArray() : null;
        } catch (Throwable t) {
            return null;
        }
    }

    /** 生成 version 52 的桥接类：每个目标一个静态方法，内部用 InterfaceMethodref 调用真接口静态方法 */
    private static byte[] genBridge(Map<String, String> bridgeNames) {
        try {
            ClassWriter cw = new ClassWriter(ClassWriter.COMPUTE_MAXS);
            cw.visit(Opcodes.V1_8, Opcodes.ACC_PUBLIC | Opcodes.ACC_FINAL | Opcodes.ACC_SYNTHETIC,
                BRIDGE, null, "java/lang/Object", null);
            for (Map.Entry<String, String> en : bridgeNames.entrySet()) {
                String key = en.getKey();
                String bname = en.getValue();
                int h = key.indexOf('#');
                if (h <= 0) return null;
                String owner = key.substring(0, h);
                String rest = key.substring(h + 1);
                int paren = rest.indexOf('(');
                if (paren <= 0) return null;
                String mname = rest.substring(0, paren);
                String desc = rest.substring(paren);
                MethodVisitor mv = cw.visitMethod(
                    Opcodes.ACC_PUBLIC | Opcodes.ACC_STATIC | Opcodes.ACC_SYNTHETIC,
                    bname, desc, null, null);
                mv.visitCode();
                int slot = 0;
                for (Type arg : Type.getArgumentTypes(desc)) {
                    switch (arg.getSort()) {
                        case Type.BOOLEAN: case Type.BYTE: case Type.CHAR: case Type.SHORT: case Type.INT:
                            mv.visitVarInsn(Opcodes.ILOAD, slot); break;
                        case Type.FLOAT:
                            mv.visitVarInsn(Opcodes.FLOAD, slot); break;
                        case Type.LONG:
                            mv.visitVarInsn(Opcodes.LLOAD, slot); break;
                        case Type.DOUBLE:
                            mv.visitVarInsn(Opcodes.DLOAD, slot); break;
                        default:
                            mv.visitVarInsn(Opcodes.ALOAD, slot); break;
                    }
                    slot += arg.getSize();
                }
                mv.visitMethodInsn(Opcodes.INVOKESTATIC, owner, mname, desc, true);
                Type ret = Type.getReturnType(desc);
                switch (ret.getSort()) {
                    case Type.VOID:
                        mv.visitInsn(Opcodes.RETURN); break;
                    case Type.BOOLEAN: case Type.BYTE: case Type.CHAR: case Type.SHORT: case Type.INT:
                        mv.visitInsn(Opcodes.IRETURN); break;
                    case Type.FLOAT:
                        mv.visitInsn(Opcodes.FRETURN); break;
                    case Type.LONG:
                        mv.visitInsn(Opcodes.LRETURN); break;
                    case Type.DOUBLE:
                        mv.visitInsn(Opcodes.DRETURN); break;
                    default:
                        mv.visitInsn(Opcodes.ARETURN); break;
                }
                mv.visitMaxs(0, 0);
                mv.visitEnd();
            }
            cw.visitEnd();
            return cw.toByteArray();
        } catch (Throwable t) {
            return null;
        }
    }

    private static int u2(byte[] d, int p) {
        return ((d[p] & 0xff) << 8) | (d[p + 1] & 0xff);
    }

    private static byte[] readAll(InputStream in) throws Exception {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[16384];
        int n;
        while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
        return out.toByteArray();
    }
}
