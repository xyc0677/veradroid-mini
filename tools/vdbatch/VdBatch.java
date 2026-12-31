import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.Arrays;

/**
 * 一个 Java 进程里连着执行多条 settings / pm 命令（宿主 lib/batch.sh 的 ab_batch）。
 * 开机后那一串设置以前每条都单独起一次 Java：512 MB / 256 MB 的 Kindle 上一条 2–3 秒，第一次启动光这些就 50 秒。
 *
 * 标准输入一行一条，空格分开（值里不能有空格）：
 *   settings put|get|delete ...            和 /system/bin/settings 一样（同一个 SettingsCmd）
 *   pm disable|disable-user|enable ...     和 /system/bin/pm 一样（同一个 Pm）；不支持 install（要长时间占着）
 *   default <表> <键> <值> <旧值,旧值…>      现在的值是列出来的（或没设过 null）才改成 <值>：不覆盖用户自己改过的
 * settings get 的结果照样写到标准输出，一条一行；其他命令的输出不要。最后一行一定是 “vdbatch: done <成功> <失败> <毫秒>”，
 * 宿主看不到这一行就按老办法逐条再做一遍。一条失败（这个包没装）不影响后面的。
 */
public final class VdBatch {
    static final PrintStream OUT = System.out;

    static String settings(String[] a) throws Exception {
        PrintStream o = System.out, e = System.err;
        ByteArrayOutputStream b = new ByteArrayOutputStream(), er = new ByteArrayOutputStream();
        System.setOut(new PrintStream(b, true)); System.setErr(new PrintStream(er, true));
        try { Class.forName("com.android.commands.settings.SettingsCmd").getMethod("main", String[].class).invoke(null, (Object) a); }
        finally { System.out.flush(); System.err.flush(); System.setOut(o); System.setErr(e); }
        if (er.size() > 0) throw new IllegalStateException(er.toString().trim());
        return b.toString().trim();
    }

    static void pm(String[] a) throws Exception {
        if (!Arrays.asList("disable", "disable-user", "enable").contains(a[0])) throw new IllegalArgumentException("pm " + a[0]);
        PrintStream o = System.out, e = System.err;
        PrintStream nul = new PrintStream(new ByteArrayOutputStream());
        System.setOut(nul); System.setErr(nul);
        int r;
        try {
            Class<?> c = Class.forName("com.android.commands.pm.Pm");
            Constructor<?> k = c.getDeclaredConstructor(); k.setAccessible(true);
            Method m = c.getMethod("run", String[].class);
            r = (Integer) m.invoke(k.newInstance(), (Object) a);
        } finally { System.setOut(o); System.setErr(e); }
        if (r != 0) throw new IllegalStateException("exit " + r);
    }

    static void one(String l) throws Exception {
        String[] w = l.split("\\s+");
        String[] a = Arrays.copyOfRange(w, 1, w.length);
        if ("settings".equals(w[0]) && a.length >= 3) { String r = settings(a); if ("get".equals(a[0])) OUT.println(r); }
        else if ("pm".equals(w[0]) && a.length >= 2) pm(a);
        else if ("default".equals(w[0]) && a.length == 4) {
            String v = settings(new String[] { "get", a[0], a[1] });
            if (v.length() == 0 || "null".equals(v) || Arrays.asList(a[3].split(",")).contains(v)) settings(new String[] { "put", a[0], a[1], a[2] });
        } else throw new IllegalArgumentException("bad line");
    }

    public static void main(String[] args) throws Exception {
        long t = System.nanoTime();
        int ok = 0, bad = 0;
        BufferedReader r = new BufferedReader(new InputStreamReader(System.in));
        for (String l; (l = r.readLine()) != null; ) {
            l = l.trim();
            if (l.length() == 0 || l.charAt(0) == '#') continue;
            try { one(l); ok++; }
            catch (Throwable e) {
                bad++;
                if (l.contains(" get ")) OUT.println("null");   // get 失败也占一行：宿主按行号取
                Throwable c = e instanceof InvocationTargetException && e.getCause() != null ? e.getCause() : e;
                System.err.println("vdbatch: " + l + ": " + c.getClass().getSimpleName() + " " + c.getMessage());
            }
        }
        OUT.println("vdbatch: done " + ok + " " + bad + " " + (System.nanoTime() - t) / 1000000L);
        OUT.flush();
        System.exit(0);
    }
}
