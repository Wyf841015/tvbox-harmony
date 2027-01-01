import java.lang.reflect.*;
import java.nio.file.*;
import java.util.*;
import jdk.tools.jlink.plugin.Plugin;
import jdk.tools.jlink.builder.ImageBuilder;
import jdk.tools.jlink.internal.*;
import jdk.tools.jlink.internal.plugins.DefaultCompressPlugin;

/**
 * Recreate a lib/modules jimage from an exploded module directory tree
 * (a directory containing one sub-directory per module) without jlink.
 * Optionally applies the same compression plugin jlink --compress=1|2 uses.
 *
 * Build (host JDK 17):
 *   javac --add-modules jdk.jlink \
 *     --add-exports jdk.jlink/jdk.tools.jlink.internal=ALL-UNNAMED \
 *     --add-exports jdk.jlink/jdk.tools.jlink.plugin=ALL-UNNAMED \
 *     --add-exports jdk.jlink/jdk.tools.jlink.builder=ALL-UNNAMED \
 *     --add-exports jdk.jlink/jdk.tools.jlink.internal.plugins=ALL-UNNAMED \
 *     -d . RecreateImage.java
 *
 * Run:
 *   java --add-exports java.base/jdk.internal.jimage=ALL-UNNAMED \
 *        --add-exports java.base/jdk.internal.module=ALL-UNNAMED \
 *        -cp . RecreateImage <srcDir> <outModules> 1
 *   level: "1" = strings-only (works on HarmonyOS device; libzip dlopen fails for "2"),
 *          "2" = strings + zip, "none" = store.
 */
public class RecreateImage {
    public static void main(String[] args) throws Exception {
        Path src = Paths.get(args[0]);
        Path out = Paths.get(args[1]);
        String level = args.length > 2 ? args[2] : "2";

        List<Archive> archives = new ArrayList<>();
        try (var s = Files.list(src)) {
            for (Path p : (Iterable<Path>) s.sorted()::iterator) {
                if (Files.isDirectory(p)) {
                    DirArchive da = new DirArchive(p, p.getFileName().toString());
                    da.open();
                    archives.add(da);
                }
            }
        }
        Set<Archive> set = new LinkedHashSet<>(archives);

        List<Plugin> plugins = new ArrayList<>();
        Plugin last = null;
        if (!"none".equals(level)) {
            DefaultCompressPlugin cp = new DefaultCompressPlugin();
            Map<String, String> conf = new HashMap<>();
            conf.put(cp.getName(), level);
            cp.configure(conf);
            plugins.add(cp);
            last = cp;
        }
        ImageBuilder builder = new ImageBuilder() {
            public java.io.DataOutputStream getJImageOutputStream() { return null; }
            public ExecutableImage getExecutableImage() { return null; }
        };
        ImagePluginStack stack = new ImagePluginStack(builder, plugins, last, false);
        ImageFileCreator.recreateJimage(out, set, stack);
        System.out.println("wrote " + out + " size=" + Files.size(out));
    }
}
