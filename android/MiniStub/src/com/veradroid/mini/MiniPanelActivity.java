package com.veradroid.mini;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.content.SharedPreferences;
import android.content.Intent;
import java.text.SimpleDateFormat;
import java.util.Date;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewTreeObserver;
import android.view.Window;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.TextView;
import android.widget.Toast;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;

public class MiniPanelActivity extends Activity {
    private static final long USER_EDIT_GUARD_MS = 1500L;
    private static final String DEFAULT_BUILD = "0.3.0";
    private static final int[] FLASH_PRESETS = {0, 1, 5, 10, 15, 20, 50, 100};   // 1 = 每页全刷（#376）
    private static final int[] ROTATE_PRESETS = {0, 90, 180, 270};

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable statusRefreshTask = new Runnable() {
        @Override
        public void run() {
            if (!isFinishing()) {
                loadState();
                refreshUi();
                // 刚开机宿主还没写出状态：只读一次的话，面板会一直显示“Wi-Fi 关、背光 0、内存 --”。隔两秒再读，最多一分钟
                if (KfbBridge.readStatus().isEmpty() && statusRetry++ < 30) handler.postDelayed(this, 2000L);
                else statusRetry = 0;
            }
        }
    };
    private int statusRetry = 0;

    private int smoothMode = 2;      // 3=清晰, 2=均衡, 4=极速
    private float contrast = 1.3f;   // 1.0..2.5
    private boolean invertOn = false;
    private int flashPages = 8;      // 0=关闭, 5/10/15/20页
    private int rotateDeg = 0;       // 0=竖屏, 90=横屏, 180=倒置, 270=反横
    private boolean wifiOn = false;
    private String wifiSsid = "";
    private boolean wifiConnected = false;
    private boolean directBoot = false;
    private boolean accelHw = false;
    private boolean autoRotate = true;
    private boolean pageKeysHw = false;
    private boolean pageKeysSwap = false;
    /** 翻页动画：0 关，1 跟手（按手指方向），7 单手（点哪边都当下一页，只有往回划才反过来，#669）。别的值是用户手改的，显示成“开”。 */
    private int animMode = 0;
    private boolean wereadCoverOn = true;
    private boolean saverTransOn = false;
    private boolean nativePanelOn = false;
    private boolean clockOverlayOn = false;
    private long lastClockSetAt = 0L;
    private long lastAnimSetAt = 0L;
    private long lastPageKeysSwapSetAt = 0L;
    private long lastWereadCoverSetAt = 0L;
    private long lastSaverTransSetAt = 0L;
    private long lastNativePanelSetAt = 0L;
    private int batteryPct = -1;
    private boolean batteryCharging = false;
    private boolean hasLight = true;
    private int lightLevel = 0;
    private int lightMax = 24;
    private boolean hasWarmth = false;
    private int warmthLevel = 0;
    private boolean hasLightAuto = false;   // 有光线传感器（status 的 haslightauto，#766）
    private boolean lightAuto = false;
    private long lastLightAutoSetAt = 0;
    private String singleApp = KfbBridge.DEFAULT_SINGLE_APP;
    private String miniBuild = DEFAULT_BUILD;
    private int memFreeMb = -1;
    private int diskFreeMb = -1;
    private boolean turboOn = true;

    private long lastLightSetAt = 0L;
    private long lastWarmthSetAt = 0L;
    private long lastModeSetAt = 0L;
    private long lastContrastSetAt = 0L;
    /*
     * 对比度（#432 KPW3：调了没效果、重开面板又是 1.3）：面板只管全局 KFB_CONTRAST，宿主存好、发给显示桥以后才在 /dev/kfb/settings
     * 里发布新值。老机型上一次 apply 要几秒，这期间关了面板再打开，面板读到的还是旧值（1.3），再点一下又从 1.3 算起，看起来就是
     * “怎么调都是 1.3”。所以：最近一次改的值记在进程里（重开面板也在），宿主还没发布出来时照旧显示它；改完 6 秒核对一次，
     * 宿主没收到就重发一次，再过 8 秒还对不上就提示、改回显示宿主实际生效的值。
     */
    private static float sContrastPending = -1f;
    private static long sContrastPendingAt = 0L;
    private boolean contrastResent = false;
    private final Runnable contrastVerifyTask = new Runnable() {
        @Override
        public void run() {
            if (isFinishing() || sContrastPending < 0f) return;
            float pub = clampContrast(parseFloat(KfbBridge.readSettings().get("KFB_CONTRAST"), 1.3f));
            if (ContrastPending.same(pub, sContrastPending)) {
                sContrastPending = -1f;
                return;
            }
            if (!contrastResent) {
                contrastResent = true;
                KfbBridge.applySetting("KFB_CONTRAST", String.format(Locale.US, "%.1f", sContrastPending));
                handler.postDelayed(this, 8000L);
                return;
            }
            sContrastPending = -1f;
            contrast = pub;
            refreshUi();
            InkUi.toast(MiniPanelActivity.this, String.format(Locale.US,
                    "对比度没能生效，现在实际是 %.1f。请稍后再试；一直这样请在“更多设置”里上传日志", pub), true);
        }
    };
    private long lastInvertSetAt = 0L;
    private long lastFlashSetAt = 0L;
    private long lastRotateSetAt = 0L;
    private long lastWifiSetAt = 0L;
    private long lastDirectBootSetAt = 0L;
    private boolean updatingSeekBars = false;

    private TextView txtTitle;
    private TextView txtBattery;
    private TextView txtTurboStatus;
    private View lightRow;
    private TextView txtLight;
    private SeekBar seekLight;
    private View warmthRow;
    private View lightAutoRow;
    private TextView btnLightAuto;
    private TextView txtWarmth;
    private SeekBar seekWarmth;
    private TextView btnClearMode;
    private TextView btnBalancedMode;
    private TextView btnFastMode;
    private TextView txtContrast;
    private TextView btnInvert;
    private TextView btnAutoFlash;
    private TextView btnRotate;
    private TextView btnWifi;
    // #430：常用开关排成一排带文字的圆形图标（Wi-Fi / 旋转 / 夜间 / 全刷）；上面四个 TextView 现在是图标下面的文字
    private QuickIcon icoWifi, icoRotate, icoInvert, icoFlash;
    private TextView btnDirectBoot;
    private TextView btnAutoRotate;
    private TextView btnAnim;
    private TextView btnWereadCover;
    private TextView btnSaverTrans;
    private TextView btnNativePanel;
    private TextView btnPanelLightStep;
    private int panelLightStep = 2;
    private long lastPanelLightStepSetAt = 0L;
    private static int normPanelLightStep(int v) { return (v >= 1 && v <= 3) ? v : 2; }
    private static int nextPanelLightStep(int cur) { return cur == 1 ? 2 : (cur == 2 ? 3 : 1); }
    private TextView btnClock;
    private TextView btnClockPos;
    private TextView btnTopGap;
    private int topGapCur = 0;
    /** 顶部留白（#388，设置 TOPGAP，dp）：点一下换下一档 */
    private static final int[] TOPGAP_STEPS = {0, 16, 24, 32, 48};
    private static String topGapName(int v) { return v <= 0 ? "关" : v + "dp"; }
    /** 点屏幕两侧翻页（#414–416，设置 TAPZONE / TAPZONE_SWAP / TAPZONE_KEY，宿主 veradroid-input 做）：点一下换下一档 */
    private static final int[] TAPZONE_STEPS = {0, 25, 33, 100};   // 100 = 全屏（R55 #442）：点哪里都下一页，左边 15% 上一页
    private int tapZoneCur = 0;
    private boolean tapZoneSwap = false, tapZoneVol = true;
    private static String tapZoneName(int v) { return v <= 0 ? "关" : v >= 100 ? "全屏" : "左右各 " + v + "%"; }
    /** 点屏翻页的风险提示（R33 / R34） */
    static final String TAPZONE_TIP = "开着时两侧的按钮、划线短按会变成翻页；点不动就先在这里关掉";   // #576：KO3 用户点两侧的划线总是跳页，不知道是这个设置
    /** 点屏翻页三个按钮改了以后刷新“推荐设置”那一行（没有推荐时为 null） */
    private Runnable recoAfterTz;
    /** 标题行里的“推荐设置 / 撤销推荐”小按钮（R59）；没有推荐时一直 GONE */
    private TextView recoTopBtn;
    private static int setInt(Map<String, String> s, String k, int def) {
        try { return Integer.parseInt(String.valueOf(s.get(k)).trim()); } catch (Throwable t) { return def; }
    }
    /**
     * 显示大小（#414/#415/#416 KPW5 字太小；设置 APP_SCALE，百分比）：点一下换下一档，标准 → 大 → 特大 → 小 → 标准。
     * 宿主按 系统密度 × 百分比 给微信读书换密度（host/boot/lib/appprof.sh appdpi_*）；应用只在启动时取密度，
     * 面板关上时发 "appdpi"，宿主看到和微信读书这次启动用的不一样就重开它。
     */
    static final int[] APP_SCALE_STEPS = {0, 113, 127, 87};
    static String appScaleName(int v) { return v == 87 ? "小" : v == 113 ? "大" : v == 127 ? "特大" : "标准"; }
    static int nextAppScale(int cur) {
        for (int i = 0; i < APP_SCALE_STEPS.length; i++) {
            if (APP_SCALE_STEPS[i] == cur) return APP_SCALE_STEPS[(i + 1) % APP_SCALE_STEPS.length];
        }
        return APP_SCALE_STEPS[1];
    }
    private TextView btnAppScale;
    private int appScaleCur = 0;
    private int appScaleOpen = 0;      // 打开面板时的值：关面板时不一样才让宿主重开微信读书
    private String clockPosCur = "tr";
    private static String clockPosName(String p) { return "tl".equals(p) ? "左上" : "bl".equals(p) ? "左下" : "br".equals(p) ? "右下" : "右上"; }
    // 面板占的矩形（屏幕像素）告诉宿主：显示桥按局部快刷画面板，底下的字会透进来、关掉后框会留影子（#144）。
    // 宿主等这一块画完，用 FBInk 对它单独做一次 GC16 整块刷新。
    private LinearLayout panelCard;
    private String lastRect;
    private boolean closeCleanSent = false;
    private boolean fullRequested = false;
    private final Runnable rectTask = new Runnable() {
        @Override
        public void run() {
            sendPanelRect();
        }
    };
    private TextView btnPageKeysSwap;
    private TextView btnUploadDiag;
    private TextView btnCheckUpdate;
    private TextView btnCleanCache;
    private TextView btnRestartMini;
    private TextView btnMoreToggle;
    private LinearLayout moreContainer;
    private boolean moreExpanded = false;
    private TextView txtDiagStatus;
    private ScrollView panelScroller;

    private boolean diagUploading = false;
    private long diagStartMtime = 0L;
    private int diagPollAttempts = 0;

    private boolean updateChecking = false;
    private long updateStartMtime = 0L;
    private int updatePollAttempts = 0;

    private boolean cacheCleaning = false;
    private long cleanStartMtime = 0L;
    private int cleanPollAttempts = 0;

    private final Runnable diagPollTask = new Runnable() {
        @Override
        public void run() {
            if (isFinishing() || !diagUploading) return;
            diagPollAttempts++;
            String res = KfbBridge.readDiagResult();
            long mt = KfbBridge.getDiagResultMtime();
            boolean fresh = (res != null) && (mt > diagStartMtime || diagPollAttempts >= 2);
            if (fresh && (res.startsWith("OK:") || res.startsWith("ERR:"))) {
                diagUploading = false;
                if (btnUploadDiag != null) {
                    btnUploadDiag.setText("上传日志");
                    styleButton(btnUploadDiag, false);
                }
                if (res.startsWith("OK:")) {
                    String id = res.substring(3).trim();
                    String msg = "日志已上传，编号 #" + id;
                    if (txtDiagStatus != null) {
                        txtDiagStatus.setText(msg);
                        txtDiagStatus.setVisibility(View.VISIBLE);
                    }
                    InkUi.toast(MiniPanelActivity.this, msg, true);
                } else {
                    String err = res.substring(4).trim();
                    if (err.isEmpty()) err = "请检查 Wi-Fi 连接";
                    String msg = "上传失败：" + err;
                    if (txtDiagStatus != null) {
                        txtDiagStatus.setText(msg);
                        txtDiagStatus.setVisibility(View.VISIBLE);
                    }
                    InkUi.toast(MiniPanelActivity.this, msg, true);
                }
                return;
            }
            if (diagPollAttempts >= 60) {
                diagUploading = false;
                if (btnUploadDiag != null) {
                    btnUploadDiag.setText("上传日志");
                    styleButton(btnUploadDiag, false);
                }
                String msg = "上传超时，请检查 Wi-Fi 后重试";
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                InkUi.toast(MiniPanelActivity.this, msg, true);
                return;
            }
            handler.postDelayed(this, 1000L);
        }
    };

    private final Runnable updatePollTask = new Runnable() {
        @Override
        public void run() {
            if (isFinishing() || !updateChecking) return;
            updatePollAttempts++;
            String res = KfbBridge.readUpdateResult();
            long mt = KfbBridge.getUpdateResultMtime();
            // Never read a stale ERR|/OK| left over from a previous run (mt <= updateStartMtime, or 1s tmpfs mtime granularity on first poll).
            boolean fresh = (res != null) && (updateStartMtime == 0L || mt > updateStartMtime);
            if (fresh && updatePollAttempts <= 1 && res.startsWith("ERR|") && updateStartMtime > 0L && mt <= updateStartMtime + 1000L) {
                handler.postDelayed(this, 1000L);
                return;
            }
            if (fresh && res.startsWith("RUN|")) {
                String progress = res.substring(4).trim();
                if (!progress.isEmpty() && txtDiagStatus != null) {
                    txtDiagStatus.setText(progress);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                resetIdleClose();
                handler.postDelayed(this, 1000L);
                return;
            }
            if (fresh && (res.startsWith("OK|") || res.startsWith("ERR|"))) {
                updateChecking = false;
                if (btnCheckUpdate != null) {
                    btnCheckUpdate.setEnabled(true);
                    btnCheckUpdate.setText("检查更新");
                    styleButton(btnCheckUpdate, false);
                }
                String msg;
                if (res.startsWith("OK|uptodate|")) {
                    String ver = res.substring("OK|uptodate|".length()).trim();
                    if (ver.isEmpty()) ver = miniBuild;
                    msg = "已是最新版本 (" + ver + ")";
                } else if (res.startsWith("OK|updated|")) {
                    String ver = res.substring("OK|updated|".length()).trim();
                    if (ver.isEmpty()) ver = miniBuild;
                    miniBuild = ver;
                    refreshUi();
                    msg = "已更新至 " + ver + "，返回 Kindle 重新进入 Mini 即可生效";
                } else if (res.startsWith("ERR|")) {
                    String err = res.substring(4).trim();
                    if (err.isEmpty()) err = "请检查 Wi-Fi 连接";
                    msg = "更新失败：" + err;
                } else {
                    msg = "更新失败：返回格式异常";
                }
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                InkUi.toast(MiniPanelActivity.this, msg, true);
                return;
            }
            if (updatePollAttempts >= 150) {
                updateChecking = false;
                if (btnCheckUpdate != null) {
                    btnCheckUpdate.setEnabled(true);
                    btnCheckUpdate.setText("检查更新");
                    styleButton(btnCheckUpdate, false);
                }
                String msg = "更新失败：检查更新超时，请检查 Wi-Fi 后重试";
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                InkUi.toast(MiniPanelActivity.this, msg, true);
                return;
            }
            handler.postDelayed(this, 1000L);
        }
    };

    private final Runnable cleanPollTask = new Runnable() {
        @Override
        public void run() {
            if (isFinishing() || !cacheCleaning) return;
            cleanPollAttempts++;
            String res = KfbBridge.readCleanResult();
            long mt = KfbBridge.getCleanResultMtime();
            boolean fresh = (res != null) && (mt > cleanStartMtime || cleanPollAttempts >= 2);
            if (fresh && (res.startsWith("OK|") || res.startsWith("ERR|"))) {
                cacheCleaning = false;
                if (btnCleanCache != null) {
                    btnCleanCache.setEnabled(true);
                    btnCleanCache.setText("清理缓存");
                    styleButton(btnCleanCache, false);
                }
                String msg;
                if (res.startsWith("OK|")) {
                    String mb = res.substring(3).trim();
                    if (mb.isEmpty()) mb = "0";
                    msg = "已释放 " + mb + " MB 缓存（书架与登录不受影响）";
                    requestFreshStatus();
                    offerGiveBack(KfbBridge.readGiveBackMb());
                } else {
                    String err = res.substring(4).trim();
                    if (err.isEmpty()) err = "清理失败";
                    msg = "清理失败：" + err;
                }
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                InkUi.toast(MiniPanelActivity.this, msg, true);
                return;
            }
            if (cleanPollAttempts >= 30) {
                cacheCleaning = false;
                if (btnCleanCache != null) {
                    btnCleanCache.setEnabled(true);
                    btnCleanCache.setText("清理缓存");
                    styleButton(btnCleanCache, false);
                }
                String msg = "清理超时，请稍后重试";
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                InkUi.toast(MiniPanelActivity.this, msg, true);
                return;
            }
            handler.postDelayed(this, 500L);
        }
    };

    /** 这台机器的总内存（KB）；读不到返回 0。 */
    /** 屏是不是 i.MX 的 EPDC（/proc/fb 里是 mxc_epdc_fb）：只有这类机型的显示程序才有“刷新兼容模式”可言。 */
    private static boolean isImxEpdc() {
        java.io.BufferedReader br = null;
        try {
            br = new java.io.BufferedReader(new java.io.FileReader("/proc/fb"));
            String line;
            while ((line = br.readLine()) != null) if (line.contains("mxc_epdc")) return true;
        } catch (Exception ignored) {
        } finally {
            try { if (br != null) br.close(); } catch (Exception ignored) { }
        }
        return false;
    }

    static int totalMemKb() {
        java.io.BufferedReader br = null;
        try {
            br = new java.io.BufferedReader(new java.io.FileReader("/proc/meminfo"));
            String l;
            while ((l = br.readLine()) != null) {
                if (l.startsWith("MemTotal:")) return Integer.parseInt(l.replaceAll("[^0-9]", ""));
            }
        } catch (Throwable ignored) {
        } finally {
            if (br != null) try { br.close(); } catch (Throwable ignored) { }
        }
        return 0;
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        overridePendingTransition(0, 0);
        loadState();
        setupWindow();
        setContentView(buildUi());
        refreshUi();
        requestFreshStatus();
        if (StatusOverlayService.enabled()) StatusOverlayService.send(this, StatusOverlayService.ACTION_HIDE);
        if (panelCard != null) {
            panelCard.getViewTreeObserver().addOnGlobalLayoutListener(new ViewTreeObserver.OnGlobalLayoutListener() {
                @Override
                public void onGlobalLayout() {
                    // 展开 / 收起“更多设置”也会变大小：等布局稳定 350 ms 再报
                    handler.removeCallbacks(rectTask);
                    if (!closeCleanSent && !isFinishing()) handler.postDelayed(rectTask, 350L);
                }
            });
        }
    }

    private String currentRect() {
        if (panelCard == null || panelCard.getWidth() <= 0 || panelCard.getHeight() <= 0) return null;
        int[] loc = new int[2];
        panelCard.getLocationOnScreen(loc);
        int m = dp(4);   // 边框和影子
        int x = Math.max(0, loc[0] - m);
        int y = Math.max(0, loc[1] - m);
        // #419：卡片在 ScrollView 里可以比屏幕高（或者滑上去一截）：只报屏幕上看得见的那一块
        int sh = getResources().getDisplayMetrics().heightPixels;
        int y1 = loc[1] + panelCard.getHeight() + m;
        if (sh > 0 && y1 > sh) y1 = sh;
        if (y1 <= y) return null;
        return x + " " + y + " " + (panelCard.getWidth() + 2 * m) + " " + (y1 - y);
    }

    private void sendPanelRect() {
        if (closeCleanSent || isFinishing()) return;
        String r = currentRect();
        if (r == null || r.equals(lastRect)) return;
        KfbBridge.sendCmd("panelclean " + (lastRect == null ? "open " : "layout ") + r);
        lastRect = r;
    }

    private void sendCloseClean() {
        if (closeCleanSent) return;
        closeCleanSent = true;
        handler.removeCallbacks(rectTask);
        // 点了“全刷清残影”：整屏闪刷已经在做了，只让宿主恢复翻页动画等，不再单刷这一块
        KfbBridge.sendCmd(!fullRequested && lastRect != null ? "panelclean close " + lastRect : "panelclean close");
        boolean clockOn = SystemClock.uptimeMillis() - lastClockSetAt < 15000L ? clockOverlayOn : StatusOverlayService.enabled();
        if (clockOn) StatusOverlayService.send(this, StatusOverlayService.ACTION_SHOW, true);
        TopGapService.sync(this);   // 顶部留白开着时白条补上（MiniStub 进程被杀过的话）
        RotLockService.sync(this);  // 横屏（90 / 270）时锁住屏幕本来的方向，应用不能把画面转回竖屏（#542 / #310）
        if (appScaleCur != appScaleOpen) {
            appScaleOpen = appScaleCur;
            KfbBridge.sendCmd("appdpi");   // 排在 apply 后面（同一个发送线程），宿主先存好设置再看
        }
    }

    private static final long IDLE_CLOSE_MS = 45000L;
    private final Runnable idleCloseTask = new Runnable() {
        @Override
        public void run() {
            if (isFinishing() || diagUploading || updateChecking) return;
            closePanel();
        }
    };

    private void resetIdleClose() {
        handler.removeCallbacks(idleCloseTask);
        handler.postDelayed(idleCloseTask, IDLE_CLOSE_MS);
    }

    @Override
    public void onUserInteraction() {
        super.onUserInteraction();
        resetIdleClose();
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        loadState();
        refreshUi();
        requestFreshStatus();
        resetIdleClose();
    }

    @Override
    protected void onResume() {
        super.onResume();
        TapZones.cover("panel", true);   // 点屏翻页：面板两侧的按钮不能变成翻页键
        requestFreshStatus();
        resetIdleClose();
    }

    @Override
    protected void onStop() {
        super.onStop();
        // 被别的界面盖住 / 被系统收掉（不是自己关的）：也要告诉宿主面板没了
        if (isFinishing()) sendCloseClean();
    }

    @Override
    protected void onPause() {
        super.onPause();
        TapZones.cover("panel", false);
        handler.removeCallbacks(idleCloseTask);
        handler.removeCallbacks(statusRefreshTask);
        handler.removeCallbacks(diagPollTask);
        handler.removeCallbacks(updatePollTask);
        handler.removeCallbacks(cleanPollTask);
        handler.removeCallbacks(contrastVerifyTask);
    }

    @Override
    public void onBackPressed() {
        closePanel();
    }

    @Override
    public void finish() {
        sendCloseClean();
        handler.removeCallbacks(idleCloseTask);
        handler.removeCallbacks(statusRefreshTask);
        handler.removeCallbacks(diagPollTask);
        handler.removeCallbacks(updatePollTask);
        handler.removeCallbacks(cleanPollTask);
        handler.removeCallbacks(contrastVerifyTask);
        super.finish();
        overridePendingTransition(0, 0);
    }

    private void closePanel() {
        sendCloseClean();
        if (wifiPicker != null) wifiPicker.cancel();
        handler.removeCallbacks(idleCloseTask);
        handler.removeCallbacks(statusRefreshTask);
        handler.removeCallbacks(diagPollTask);
        handler.removeCallbacks(updatePollTask);
        handler.removeCallbacks(cleanPollTask);
        handler.removeCallbacks(contrastVerifyTask);
        try {
            finishAndRemoveTask();
        } catch (Throwable ignored) {
            finish();
        }
        overridePendingTransition(0, 0);
    }

    private void requestFreshStatus() {
        KfbBridge.sendCmd("status");
        handler.removeCallbacks(statusRefreshTask);
        handler.postDelayed(statusRefreshTask, 300L);
        handler.postDelayed(statusRefreshTask, 900L);
    }

    private void setupWindow() {
        Window w = getWindow();
        if (w != null) {
            w.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            w.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT);
        }
    }

    private void loadState() {
        long now = SystemClock.uptimeMillis();
        Map<String, String> s = KfbBridge.readSettings();
        Map<String, String> st = KfbBridge.readStatus(this);
        singleApp = KfbBridge.getSingleApp(s);
        if (now - lastModeSetAt > USER_EDIT_GUARD_MS) {
            smoothMode = parseInt(s.get("KFB_SMOOTH"), 2);
        }
        if (now - lastContrastSetAt > USER_EDIT_GUARD_MS) {
            float pub = clampContrast(parseFloat(s.get("KFB_CONTRAST"), 1.3f));
            contrast = ContrastPending.shown(pub, sContrastPending, sContrastPendingAt, now);   // 宿主还没把刚改的值发布出来时显示刚改的
            if (sContrastPending >= 0f && (ContrastPending.same(pub, sContrastPending)
                    || now - sContrastPendingAt >= ContrastPending.HOLD_MS)) sContrastPending = -1f;
        }
        if (now - lastInvertSetAt > USER_EDIT_GUARD_MS) {
            String invVal = s.get("KFB_INVERT");
            if (invVal == null) invVal = st.get("invert");
            invertOn = "1".equals(invVal);
        }
        if (now - lastFlashSetAt > USER_EDIT_GUARD_MS) {
            flashPages = Math.max(0, parseInt(s.get("KFB_FLASH"), 8));
        }
        if (now - lastRotateSetAt > USER_EDIT_GUARD_MS) {
            int rd = parseInt(s.get("KFB_ROTATE"), 0);
            rotateDeg = (rd == 90 || rd == 180 || rd == 270) ? rd : 0;
        }
        accelHw = "1".equals(s.get("ACCEL_HW"));
        autoRotate = !"0".equals(s.get("KFB_AUTO_ROTATE"));
        // 没有实体翻页键但能接蓝牙翻页器的机型（Scribe / KT6 / KS2，#387）也要能改方向：对调同时管蓝牙翻页器
        pageKeysHw = "1".equals(s.get("PAGE_KEYS_HW")) || "1".equals(s.get("BT_HW"));
        if (now - lastPageKeysSwapSetAt > USER_EDIT_GUARD_MS) {
            pageKeysSwap = "1".equals(s.get("PAGE_KEYS_SWAP"));
        }
        if (now - lastAnimSetAt > USER_EDIT_GUARD_MS) {
            animMode = parseInt(s.get("KFB_ANIM_MODE"), 0);
        }
        if (now - lastWereadCoverSetAt > USER_EDIT_GUARD_MS) {
            String wc = readFirstLine("/dev/kfb/weread-cover");
            if ("0".equals(wc) || "1".equals(wc)) {
                wereadCoverOn = "1".equals(wc);
            } else {
                wereadCoverOn = !"0".equals(s.get("KFB_SAVER_WEREAD_COVER"));
            }
        }
        if (now - lastSaverTransSetAt > USER_EDIT_GUARD_MS) {
            String stv = readFirstLine("/dev/kfb/saver-trans");
            if ("0".equals(stv) || "1".equals(stv)) {
                saverTransOn = "1".equals(stv);
            } else {
                saverTransOn = "1".equals(s.get("KFB_SAVER_TRANS"));
            }
        }
        if (now - lastNativePanelSetAt > USER_EDIT_GUARD_MS) {
            String npv = readFirstLine("/dev/kfb/native-panel");
            if ("0".equals(npv) || "1".equals(npv)) {
                nativePanelOn = "1".equals(npv);
            } else {
                nativePanelOn = "1".equals(s.get("NATIVE_PANEL")) || "1".equals(s.get("MINI_NATIVE_PANEL"));
            }
        }
        if (now - lastPanelLightStepSetAt > USER_EDIT_GUARD_MS) {
            panelLightStep = normPanelLightStep(parseInt(s.get("PANEL_LIGHT_STEP"), 2));
        }
        if (now - lastClockSetAt > USER_EDIT_GUARD_MS) {
            clockOverlayOn = "1".equals(s.get("CLOCK_OVERLAY"));
        }
        if (now - lastWifiSetAt > USER_EDIT_GUARD_MS) {
            wifiOn = "1".equals(st.get("wifi"));
        }
        String ssidRaw = st.get("ssid");
        wifiSsid = ssidRaw != null ? ssidRaw.trim() : "";
        String lanRaw = st.get("lanip");
        wifiConnected = (lanRaw != null && !lanRaw.trim().isEmpty()) || !wifiSsid.isEmpty();
        if (now - lastDirectBootSetAt > USER_EDIT_GUARD_MS) {
            directBoot = "1".equals(st.get("directboot"));
        }

        int parsedBat = parseInt(st.get("battery"), -1);
        if (parsedBat >= 0 && parsedBat <= 100) {
            batteryPct = parsedBat;
            batteryCharging = "1".equals(st.get("charging"));
        }

        hasLight = !"0".equals(st.get("haslight"));
        int parsedMax = parseInt(st.get("lightmax"), 24);
        lightMax = (parsedMax > 0 && parsedMax <= 100) ? parsedMax : 24;
        if (now - lastLightSetAt > USER_EDIT_GUARD_MS && st.containsKey("light")) {
            lightLevel = clampRange(parseInt(st.get("light"), lightLevel), 0, lightMax);
        }

        hasLightAuto = "1".equals(st.get("haslightauto"));
        if (now - lastLightAutoSetAt > USER_EDIT_GUARD_MS) lightAuto = "1".equals(st.get("lightauto"));
        hasWarmth = "1".equals(st.get("haswarmth"));
        if (now - lastWarmthSetAt > USER_EDIT_GUARD_MS && st.containsKey("warmth")) {
            warmthLevel = clampRange(parseInt(st.get("warmth"), warmthLevel), 0, lightMax);
        }

        String mb = st.get("minibuild");
        if (mb != null && !mb.trim().isEmpty()) {
            miniBuild = mb.trim();
        }
        String mf = st.get("memfree_mb");
        if (mf == null) mf = st.get("memavail_mb");
        memFreeMb = parseInt(mf, memFreeMb);
        diskFreeMb = parseInt(st.get("diskfree_mb"), diskFreeMb);
        String tb = st.get("turbo");
        if (tb != null) {
            turboOn = !"0".equals(tb.trim());
        }
    }

    private View buildUi() {
        FrameLayout backdrop = new FrameLayout(this);
        backdrop.setBackgroundColor(Color.TRANSPARENT);
        backdrop.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                closePanel();
            }
        });

        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setClickable(true);
        GradientDrawable cardBg = new GradientDrawable();
        cardBg.setCornerRadius(dp(10));   // 和完整版桌面同一套：圆角细框
        cardBg.setColor(Color.WHITE);
        cardBg.setStroke(dp(2), Color.BLACK);
        card.setBackground(cardBg);
        panelCard = card;
        int pad = dp(10);
        card.setPadding(pad, pad, pad, pad);

        // Header row: title + battery + FULL refresh + close
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);

        LinearLayout titleBox = new LinearLayout(this);
        titleBox.setOrientation(LinearLayout.VERTICAL);

        txtTitle = new TextView(this);
        txtTitle.setText("VeraDroid Mini " + miniBuild);
        txtTitle.setTextColor(Color.BLACK);
        txtTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        txtTitle.setTypeface(Typeface.DEFAULT_BOLD);
        titleBox.addView(txtTitle);

        txtBattery = new TextView(this);
        txtBattery.setTextColor(Color.BLACK);
        txtBattery.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        txtBattery.setTypeface(Typeface.DEFAULT_BOLD);
        titleBox.addView(txtBattery);

        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        header.addView(titleBox, titleLp);

        // 推荐设置（R34）的入口（R59，#458）：原来是“更多设置”里点屏翻页下面的一整行，菜单超过一屏时正好落在第一屏最下面，
        // 往上划的手指一落就是它。现在是标题行里的小按钮（不占整行、不在滚动区里），有推荐时才显示，下面推荐设置那段接线
        recoTopBtn = makeButton("推荐设置", false);
        recoTopBtn.setVisibility(View.GONE);
        LinearLayout.LayoutParams recoTopLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        recoTopLp.rightMargin = dp(8);
        header.addView(recoTopBtn, recoTopLp);

        TextView btnFull = makeButton("全刷清残影", false);
        btnFull.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                fullRequested = true;
                KfbBridge.sendCmd("clear");
                closePanel();
            }
        });
        header.addView(btnFull);

        TextView btnClose = makeButton("关闭", false);
        btnClose.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                closePanel();
            }
        });
        LinearLayout.LayoutParams closeLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        closeLp.leftMargin = dp(8);
        header.addView(btnClose, closeLp);
        card.addView(header);

        txtTurboStatus = new TextView(this);
        txtTurboStatus.setTextColor(Color.BLACK);
        txtTurboStatus.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        txtTurboStatus.setMaxLines(2);
        LinearLayout.LayoutParams turboLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        turboLp.topMargin = dp(4);
        card.addView(txtTurboStatus, turboLp);

        // #430：常用开关一排圆形图标，下面写当前状态（参考 KOReader 顶部图标行）
        LinearLayout quickRow = makeRow(dp(12));
        quickRow.setGravity(Gravity.TOP);
        icoWifi = new QuickIcon(this, QuickIcon.WIFI);
        btnWifi = addQuick(quickRow, icoWifi, "Wi-Fi", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                lastWifiSetAt = SystemClock.uptimeMillis();
                wifiOn = !wifiOn;
                KfbBridge.sendCmd(wifiOn ? "wifi 1" : "wifi 0");
                refreshUi();
            }
        });
        // #734：长按直接选网络（和“更多设置”里的“Wi-Fi 网络”一样）
        View.OnLongClickListener pickWifi = new View.OnLongClickListener() {
            @Override
            public boolean onLongClick(View v) { openWifiPicker(); return true; }
        };
        ((View) btnWifi.getParent()).setOnLongClickListener(pickWifi);
        icoRotate = new QuickIcon(this, QuickIcon.ROTATE);
        btnRotate = addQuick(quickRow, icoRotate, "竖屏", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                cycleRotate();
            }
        });
        icoInvert = new QuickIcon(this, QuickIcon.NIGHT);
        btnInvert = addQuick(quickRow, icoInvert, "夜间", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                toggleInvert();
            }
        });
        icoFlash = new QuickIcon(this, QuickIcon.FLASH);
        btnAutoFlash = addQuick(quickRow, icoFlash, "全刷 关", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                cycleAutoFlash();
            }
        });
        card.addView(quickRow);
        card.addView(makeRule(), ruleParams(dp(10)));

        // Row 0: Backlight (frontlight) control
        LinearLayout lightContainer = makeRow(dp(6));
        lightRow = lightContainer;
        TextView btnLightMinus = makeStepButton("−");
        btnLightMinus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stepLight(-1);
            }
        });
        lightContainer.addView(btnLightMinus);

        LinearLayout lightMid = new LinearLayout(this);
        lightMid.setOrientation(LinearLayout.VERTICAL);
        lightMid.setGravity(Gravity.CENTER_HORIZONTAL);
        txtLight = new TextView(this);
        txtLight.setGravity(Gravity.CENTER);
        txtLight.setTextColor(Color.BLACK);
        txtLight.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        lightMid.addView(txtLight);

        seekLight = new SeekBar(this);
        InkUi.styleSlimSeekBar(this, seekLight);   // #430：细轨道 + 小拖块，触摸高度不变
        seekLight.setMax(lightMax);
        seekLight.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (updatingSeekBars || !fromUser) return;
                lightLevel = clampRange(progress, 0, lightMax);
                txtLight.setText(formatLightText(lightLevel, lightMax));
            }

            @Override
            public void onStartTrackingTouch(SeekBar seekBar) {}

            @Override
            public void onStopTrackingTouch(SeekBar seekBar) {
                if (updatingSeekBars) return;
                setLightLevel(seekBar.getProgress());
            }
        });
        lightMid.addView(seekLight, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        LinearLayout.LayoutParams midLp = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        midLp.leftMargin = dp(8);
        midLp.rightMargin = dp(8);
        lightContainer.addView(lightMid, midLp);

        TextView btnLightPlus = makeStepButton("+");
        btnLightPlus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stepLight(1);
            }
        });
        lightContainer.addView(btnLightPlus);
        card.addView(lightContainer);

        // Optional Row 0b: Warmth control (only shown when hardware supports it)
        LinearLayout warmthContainer = makeRow(dp(8));
        warmthRow = warmthContainer;
        TextView btnWarmMinus = makeStepButton("−");
        btnWarmMinus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stepWarmth(-1);
            }
        });
        warmthContainer.addView(btnWarmMinus);

        LinearLayout warmthMid = new LinearLayout(this);
        warmthMid.setOrientation(LinearLayout.VERTICAL);
        warmthMid.setGravity(Gravity.CENTER_HORIZONTAL);
        txtWarmth = new TextView(this);
        txtWarmth.setGravity(Gravity.CENTER);
        txtWarmth.setTextColor(Color.BLACK);
        txtWarmth.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        warmthMid.addView(txtWarmth);

        seekWarmth = new SeekBar(this);
        InkUi.styleSlimSeekBar(this, seekWarmth);
        seekWarmth.setMax(lightMax);
        seekWarmth.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (updatingSeekBars || !fromUser) return;
                warmthLevel = clampRange(progress, 0, lightMax);
                txtWarmth.setText(formatWarmthText(warmthLevel, lightMax));
            }

            @Override
            public void onStartTrackingTouch(SeekBar seekBar) {}

            @Override
            public void onStopTrackingTouch(SeekBar seekBar) {
                if (updatingSeekBars) return;
                setWarmthLevel(seekBar.getProgress());
            }
        });
        warmthMid.addView(seekWarmth, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        LinearLayout.LayoutParams wMidLp = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        wMidLp.leftMargin = dp(8);
        wMidLp.rightMargin = dp(8);
        warmthContainer.addView(warmthMid, wMidLp);

        TextView btnWarmPlus = makeStepButton("+");
        btnWarmPlus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stepWarmth(1);
            }
        });
        warmthContainer.addView(btnWarmPlus);
        card.addView(warmthContainer);

        // 自动亮度（#766）：只有真有光线传感器的机型才显示；手动调亮度时宿主会关掉它（cmd.sh light_set）
        LinearLayout autoRow = makeRow(dp(8));
        lightAutoRow = autoRow;
        btnLightAuto = makeFlexButton("自动亮度：关", autoRow, 0);
        btnLightAuto.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                lightAuto = !lightAuto;
                lastLightAutoSetAt = SystemClock.uptimeMillis();
                KfbBridge.sendCmd("lightauto " + (lightAuto ? "1" : "0"));
                refreshUi();
                InkUi.toast(MiniPanelActivity.this, lightAuto
                        ? "已打开自动亮度：按周围光线调背光，手动调一次就会关掉" : "已关闭自动亮度", false);
            }
        });
        card.addView(autoRow);
        card.addView(makeRule(), ruleParams(dp(10)));

        // Row 1: Refresh mode (清晰 / 均衡 / 极速)
        LinearLayout modeRow = makeRow(dp(10));
        btnClearMode = makeFlexButton("清晰", modeRow, 0);
        btnBalancedMode = makeFlexButton("均衡", modeRow, dp(8));
        btnFastMode = makeFlexButton("极速", modeRow, dp(8));

        btnClearMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                // 老机型（512 MB 级：PW3 / PW4 / Voyage / Oasis / KT4 等）上“清晰”用最准的灰度刷新，每次刷新明显更慢；
                // 用户诊断里同机型“觉得卡”的一组选清晰的比例高得多，点的时候说一声（只提示，不拦）
                if (smoothMode != 3 && isSlowDevice()) {
                    InkUi.toast(MiniPanelActivity.this, "清晰档在这台机器上刷新会明显变慢，翻页、滚动觉得卡可以换回“均衡”", true);
                }
                setSmoothMode(3);
            }
        });
        btnBalancedMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                setSmoothMode(2);
            }
        });
        btnFastMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                setSmoothMode(4);
            }
        });
        card.addView(modeRow);

        // Row 2: Contrast - / value / +
        LinearLayout contrastRow = makeRow(dp(8));
        TextView btnMinus = makeFlexButton("对比度 -", contrastRow, 0);
        txtContrast = new TextView(this);
        txtContrast.setGravity(Gravity.CENTER);
        txtContrast.setTextColor(Color.BLACK);
        txtContrast.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        txtContrast.setTypeface(Typeface.DEFAULT_BOLD);
        LinearLayout.LayoutParams valLp = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        valLp.leftMargin = dp(8);
        contrastRow.addView(txtContrast, valLp);
        TextView btnPlus = makeFlexButton("对比度 +", contrastRow, dp(8));

        btnMinus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stepContrast(-0.1f);
            }
        });
        btnPlus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stepContrast(0.1f);
            }
        });
        card.addView(contrastRow);

        // Crisp 1dp hairline divider matching Mainline BlocksPanel card style
        card.addView(makeRule(), ruleParams(dp(10)));

        // Row 3: Core Actions — Reopen Reading App + Return to Kindle + Full Exit
        LinearLayout actionRow = makeRow(dp(10));
        TextView btnReopen = makeFlexButton("回阅读应用", actionRow, 0);
        btnReopen.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                Intent launch = getPackageManager().getLaunchIntentForPackage(singleApp);
                if (launch != null) {
                    launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
                    try {
                        startActivity(launch);
                    } catch (Throwable ignored) {}
                }
                finish();
                overridePendingTransition(0, 0);
            }
        });
        TextView btnExit = makeFlexButton("返回 Kindle", actionRow, dp(8));
        styleButton(btnExit, true);
        btnExit.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                KfbBridge.sendCmd("exit");
                closePanel();
            }
        });
        TextView btnQuitFull = makeFlexButton("完全退出", actionRow, dp(8));
        btnQuitFull.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                new InkUi.Builder(MiniPanelActivity.this)
                        .title("完全退出 VeraDroid Mini")
                        .message("将彻底关闭 Android 容器并释放全部内存（不保留后台冻结），确定退出吗？")
                        .negative("取消", null)
                        .positive("完全退出", new Runnable() {
                            @Override
                            public void run() {
                                KfbBridge.sendCmd("quit_full");
                                closePanel();
                            }
                        })
                        .show();
            }
        });
        card.addView(actionRow);

        // Row 4: 1-tap expandable "更多设置" drawer (keeps default pull-down ultra-compact)
        LinearLayout moreToggleRow = makeRow(dp(8));
        btnMoreToggle = makeFlexButton("更多设置 +", moreToggleRow, 0);
        btnMoreToggle.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                moreExpanded = !moreExpanded;
                if (moreContainer != null) {
                    moreContainer.setVisibility(moreExpanded ? View.VISIBLE : View.GONE);
                }
                btnMoreToggle.setText(moreExpanded ? "收起更多设置 -" : "更多设置 +");
            }
        });
        card.addView(moreToggleRow);

        // Expandable container for infrequent toggles & maintenance tools (collapsed by default)
        moreContainer = new LinearLayout(this);
        moreContainer.setOrientation(LinearLayout.VERTICAL);
        moreContainer.setVisibility(View.GONE);

        // #734：选择 / 连接 Wi-Fi 网络，不用先回 Kindle 设置
        LinearLayout wifiRow = makeRow(dp(8));
        TextView btnWifiPick = makeFlexButton("选择 Wi-Fi 网络", wifiRow, 0);
        btnWifiPick.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) { openWifiPicker(); }
        });
        moreContainer.addView(wifiRow);

        // More Row A: Direct-Boot + Page-Turn Anim + Auto-Rotate (if ACCEL_HW) + Page-Key Swap (if PAGE_KEYS_HW)
        LinearLayout toggleRow = makeRow(dp(8));
        btnDirectBoot = makeFlexButton("开机直进：关", toggleRow, 0);
        btnDirectBoot.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                lastDirectBootSetAt = SystemClock.uptimeMillis();
                directBoot = !directBoot;
                KfbBridge.sendCmd(directBoot ? "directboot 1" : "directboot 0");
                refreshUi();
                handler.removeCallbacks(statusRefreshTask);
                handler.postDelayed(statusRefreshTask, 800L);
            }
        });
        btnAnim = makeFlexButton("翻页动画：关", toggleRow, dp(8));
        btnAnim.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                animMode = animMode == 0 ? 1 : animMode == 1 ? 7 : 0;
                lastAnimSetAt = SystemClock.uptimeMillis();
                KfbBridge.applySetting("KFB_ANIM_MODE", String.valueOf(animMode));
                refreshUi();
            }
        });
        if (accelHw) {
            btnAutoRotate = makeFlexButton("重力：开", toggleRow, dp(8));
            btnAutoRotate.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    autoRotate = !autoRotate;
                    KfbBridge.applySetting("KFB_AUTO_ROTATE", autoRotate ? "1" : "0");
                    refreshUi();
                }
            });
        }
        if (pageKeysHw) {
            btnPageKeysSwap = makeFlexButton("翻页键 / 蓝牙翻页器：默认", toggleRow, dp(8));
            btnPageKeysSwap.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    pageKeysSwap = !pageKeysSwap;
                    lastPageKeysSwapSetAt = SystemClock.uptimeMillis();
                    KfbBridge.applySetting("PAGE_KEYS_SWAP", pageKeysSwap ? "1" : "0");
                    refreshUi();
                }
            });
        }
        moreContainer.addView(toggleRow);

        // More Row B: Cover Screensaver + Transparent Screensaver + 0ms Native Panel
        LinearLayout extraRow = makeRow(dp(8));
        btnWereadCover = makeFlexButton("封面屏保：开", extraRow, 0);
        btnWereadCover.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                wereadCoverOn = !wereadCoverOn;
                lastWereadCoverSetAt = SystemClock.uptimeMillis();
                KfbBridge.sendCmd("wereadcover " + (wereadCoverOn ? "1" : "0"));
                if (wereadCoverOn && saverTransOn) {
                    saverTransOn = false;
                    lastSaverTransSetAt = SystemClock.uptimeMillis();
                    KfbBridge.sendCmd("savertrans 0");
                }
                refreshUi();
            }
        });
        btnSaverTrans = makeFlexButton("透明屏保：关", extraRow, dp(8));
        btnSaverTrans.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                saverTransOn = !saverTransOn;
                lastSaverTransSetAt = SystemClock.uptimeMillis();
                KfbBridge.sendCmd("savertrans " + (saverTransOn ? "1" : "0"));
                refreshUi();
            }
        });
        btnNativePanel = makeFlexButton("极速面板(0ms)：关", extraRow, dp(8));
        btnNativePanel.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                nativePanelOn = !nativePanelOn;
                lastNativePanelSetAt = SystemClock.uptimeMillis();
                KfbBridge.sendCmd("nativepanel " + (nativePanelOn ? "1" : "0"));
                refreshUi();
                String msg = nativePanelOn
                        ? "已开启极速原生面板 (0ms)，下次下拉零内存瞬开；点 Full Panel 可切回完整面板"
                        : "已切回完整面板";
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
                InkUi.toast(MiniPanelActivity.this, msg, false);
            }
        });
        moreContainer.addView(extraRow);

        // More Row B1b: 极速面板背光步进幅度（#490，PANEL_LIGHT_STEP=1|2|3，默认 2）
        LinearLayout panelStepRow = makeRow(dp(8));
        btnPanelLightStep = makeFlexButton("极速面板背光步进：±2", panelStepRow, 0);
        btnPanelLightStep.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                panelLightStep = nextPanelLightStep(panelLightStep);
                lastPanelLightStepSetAt = SystemClock.uptimeMillis();
                KfbBridge.applySetting("PANEL_LIGHT_STEP", String.valueOf(panelLightStep));
                refreshUi();
                InkUi.toast(MiniPanelActivity.this,
                        "极速面板背光/暖光步进已设为 ±" + panelLightStep + "（默认 ±2）", false);
            }
        });
        moreContainer.addView(panelStepRow);

        // More Row B2: 阅读时右上角显示时间和电量（#131）
        LinearLayout clockRow = makeRow(dp(8));
        btnClock = makeFlexButton("阅读时显示时间电量：关", clockRow, 0);
        btnClock.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                clockOverlayOn = !clockOverlayOn;
                lastClockSetAt = SystemClock.uptimeMillis();
                KfbBridge.applySetting("CLOCK_OVERLAY", clockOverlayOn ? "1" : "0");
                // 面板开着时浮层先藏着（关面板时会按设置显示 / 收掉）；关的时候马上收掉
                if (!clockOverlayOn) StatusOverlayService.send(MiniPanelActivity.this, StatusOverlayService.ACTION_STOP);
                refreshUi();
            }
        });
        // 时间电量放在哪个角（#188）：点一下换下一个位置
        clockPosCur = StatusOverlayService.pos();
        btnClockPos = makeFlexButton("位置：" + clockPosName(clockPosCur), clockRow, dp(8));
        btnClockPos.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                String cur = clockPosCur;
                String next = "tr".equals(cur) ? "tl" : "tl".equals(cur) ? "bl" : "bl".equals(cur) ? "br" : "tr";
                clockPosCur = next;
                KfbBridge.applySetting("CLOCK_POS", next);
                btnClockPos.setText("位置：" + clockPosName(next));
            }
        });
        // 时间电量从角上往里挪几档（#435：往里挪一点落在微信读书搜索框的位置，不用顶部留白）
        final int[] clockInset = { StatusOverlayService.inset() };
        final TextView btnClockInset = makeFlexButton("往里挪：" + clockInset[0], clockRow, dp(8));
        btnClockInset.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                clockInset[0] = (clockInset[0] + 1) % 4;
                KfbBridge.applySetting("CLOCK_INSET", String.valueOf(clockInset[0]));
                btnClockInset.setText("往里挪：" + clockInset[0]);
            }
        });
        moreContainer.addView(clockRow);

        // 回 Kindle 的方式（性能数据 12-22：老内核的 512 MB 机型没有内存分组，进 Android 时只能把 Kindle 的界面程序整个停掉，
        // 回 Kindle 要冷启动，中位数 68 秒）。可选“更快”：Kindle 的框架留着不停、书库程序冻住（宿主 KINDLE_UI=freeze），回来不用冷启动，
        // 代价是 Android 运行时少约 50 MB 内存。默认不变；256 MB 档的机型承受不起这 50 MB，不显示这一项。
        if (totalMemKb() > 350000) {
            LinearLayout kuiRow = makeRow(dp(8));
            final String kuiCur = KfbBridge.readSettings().get("KINDLE_UI");
            final boolean[] kuiFast = { "freeze".equals(kuiCur) || "keep".equals(kuiCur) };
            final TextView btnKui = makeFlexButton(kuiFast[0] ? "回 Kindle：更快（多占内存，实验）" : "回 Kindle：省内存（默认）", kuiRow, 0);
            btnKui.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    kuiFast[0] = !kuiFast[0];
                    // freeze：Kindle 的框架不停、书库程序冻住（宿主 framework.sh）；宿主收到这一项会清掉“上次吃不消”的标记再试
                    KfbBridge.applySetting("KINDLE_UI", kuiFast[0] ? "freeze" : "default");
                    btnKui.setText(kuiFast[0] ? "回 Kindle：更快（多占内存，实验）" : "回 Kindle：省内存（默认）");
                    android.widget.Toast.makeText(MiniPanelActivity.this,
                        kuiFast[0] ? "下次启动 Mini 后生效：回 Kindle 更快，但阅读时可用内存少约 50 MB；觉得变卡就改回来"
                                   : "下次启动 Mini 后生效：恢复默认", android.widget.Toast.LENGTH_LONG).show();
                }
            });
            moreContainer.addView(kuiRow);
        }

        // 老机型刷新兼容模式（反馈 #413，完整版 2.0.151 起就有，Mini 以前没有）：只在 i.MX 屏的机型上显示（PW2–PW4 / Voyage / Oasis / KT4…）。
        // 打开后显示程序改回以前的刷新等待方式，用来对付“按一次不翻页、按第二次跳两页”。KO3 默认开（机型配置），其余默认关；改了宿主当场重启显示程序。
        if (isImxEpdc()) {
            LinearLayout wlRow = makeRow(dp(8));
            final boolean[] wlOn = { "1".equals(KfbBridge.readSettings().get("EPD_IMX_WAITLOCK")) };
            final TextView btnWl = makeFlexButton(wlOn[0] ? "刷新兼容模式：开" : "刷新兼容模式：关", wlRow, 0);
            btnWl.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    wlOn[0] = !wlOn[0];
                    // 关要明确写 0：有的机型（KO3）机型配置里默认是开，写 default 关不掉
                    KfbBridge.applySetting("EPD_IMX_WAITLOCK", wlOn[0] ? "1" : "0");
                    btnWl.setText(wlOn[0] ? "刷新兼容模式：开" : "刷新兼容模式：关");
                    android.widget.Toast.makeText(MiniPanelActivity.this,
                        wlOn[0] ? "已打开：翻页偶尔“按一次不翻、再按跳两页”时试试它；屏幕会重画一次"
                                : "已关闭：恢复默认的刷新方式；屏幕会重画一次", android.widget.Toast.LENGTH_LONG).show();
                }
            });
            moreContainer.addView(wlRow);
        }

        // 系统字体（反馈 #424，R54）：选 veradroid-mini/fonts、Kindle 的 fonts 文件夹或 Kindle 自带的字体，重启 Mini 生效。
        // 默认“补字”：只加在回退链最后，外观不变，缺的特殊符号 / 生僻字才用它；“整体替换”= 所有应用的默认字体换成它。
        // 宿主那边带着它连续两次没开机完成就自动退回原样字体（container.sh 的 sysfont_prepare）
        LinearLayout fontRow = makeRow(dp(8));
        final Map<String, String> fontS = KfbBridge.readSettings();
        final TextView btnFont = makeFlexButton(SysFont.buttonText(fontS), fontRow, 0);
        final TextView btnFontMode = makeFlexButton("方式：" + SysFont.modeName(fontS.get("SYSTEM_FONT_MODE")), fontRow, dp(8));
        final String[] fontModeCur = { SysFont.mode(fontS.get("SYSTEM_FONT_MODE")) };
        btnFont.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                final long before = KfbBridge.getFontsMtime();
                KfbBridge.sendCmd("fontlist");
                btnFont.setText("正在查找字体…");
                final long t0 = SystemClock.uptimeMillis();
                handler.postDelayed(new Runnable() {
                    @Override
                    public void run() {
                        if (isFinishing()) return;
                        resetIdleClose();   // 等列表时面板别自己关掉
                        // 宿主要读每个字体的文件头，慢机上要等十几秒；等不到就用上一次的列表（没有就提示放字体）
                        boolean fresh = KfbBridge.getFontsMtime() != before;
                        if (!fresh && SystemClock.uptimeMillis() - t0 < 60000) { handler.postDelayed(this, 300); return; }
                        btnFont.setText(SysFont.buttonText(KfbBridge.readSettings()));
                        showFontPicker(btnFont, fontModeCur[0]);
                    }
                }, 300);
            }
        });
        btnFontMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                final String next = SysFont.MODE_REPLACE.equals(fontModeCur[0]) ? SysFont.MODE_FALLBACK : SysFont.MODE_REPLACE;
                fontModeCur[0] = next;
                KfbBridge.applySetting("SYSTEM_FONT_MODE", next);
                btnFontMode.setText("方式：" + SysFont.modeName(next));
                String c = SysFont.cur(KfbBridge.readSettings());
                if (!c.isEmpty()) {
                    btnFont.setText(SysFont.pendingText(c));
                    askRestartForFont(SysFont.MODE_REPLACE.equals(next)
                            ? "改成“整体替换”：所有应用的默认字体都换成所选字体，外观会变（中文字体只换汉字和中文标点，西文和引号照旧，免得引号和字叠在一起）。"
                            : "改成“补字”：外观不变，只有原来显示不出来的字才用所选字体。");
                } else {
                    InkUi.toast(MiniPanelActivity.this, "方式已改成“" + SysFont.modeName(next) + "”，选了字体并重启 Mini 后生效", false);
                }
            }
        });
        moreContainer.addView(fontRow);
        moreContainer.addView(makeNote(FONT_TIP));

        // 点屏幕两侧翻页（反馈 #414–416）：微信读书在前台时短按屏幕左 / 右侧 = 上 / 下一页（宿主 veradroid-input 把点按换成按键），
        // 中间、长按、滑动、两指照常；面板、密码键盘开着时不换（TapZones）。“对调”换左右，“按键”在音量键 / 翻页键之间换
        Map<String, String> tzS = KfbBridge.readSettings();
        tapZoneCur = setInt(tzS, "TAPZONE", 0);
        tapZoneSwap = setInt(tzS, "TAPZONE_SWAP", 0) == 1;
        tapZoneVol = setInt(tzS, "TAPZONE_KEY", 1) != 0;
        LinearLayout tzRow = makeRow(dp(8));
        final TextView btnTz = makeFlexButton("点屏翻页：" + tapZoneName(tapZoneCur), tzRow, 0);
        final TextView btnTzSwap = makeFlexButton("左右对调：" + (tapZoneSwap ? "开" : "关"), tzRow, dp(8));
        final TextView btnTzKey = makeFlexButton("按键：" + (tapZoneVol ? "音量键" : "翻页键"), tzRow, dp(8));
        btnTz.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                int next = TAPZONE_STEPS[0];
                for (int i = 0; i < TAPZONE_STEPS.length; i++) {
                    if (TAPZONE_STEPS[i] > tapZoneCur) { next = TAPZONE_STEPS[i]; break; }
                }
                tapZoneCur = next;
                KfbBridge.applySetting("TAPZONE", String.valueOf(next));
                btnTz.setText("点屏翻页：" + tapZoneName(next));
                if (recoAfterTz != null) recoAfterTz.run();
                InkUi.toast(MiniPanelActivity.this, next == 0 ? "点屏翻页已关：点哪里都交给微信读书"
                        : next == 100 ? "全屏点按翻页：短按哪里都是下一页，只有左边 15% 的窄边是上一页（左右对调时在右边），顶部和底部照常\n" + TAPZONE_TIP
                        : "点屏翻页：短按左侧 " + next + "% 上一页、右侧 " + next + "% 下一页，中间照常\n" + TAPZONE_TIP, false);
            }
        });
        btnTzSwap.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                tapZoneSwap = !tapZoneSwap;
                KfbBridge.applySetting("TAPZONE_SWAP", tapZoneSwap ? "1" : "0");
                btnTzSwap.setText("左右对调：" + (tapZoneSwap ? "开" : "关"));
                if (recoAfterTz != null) recoAfterTz.run();
            }
        });
        btnTzKey.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                tapZoneVol = !tapZoneVol;
                KfbBridge.applySetting("TAPZONE_KEY", tapZoneVol ? "1" : "0");
                btnTzKey.setText("按键：" + (tapZoneVol ? "音量键" : "翻页键"));
                if (recoAfterTz != null) recoAfterTz.run();
            }
        });
        moreContainer.addView(tzRow);
        // R33 风险提示：两侧的短按变成翻页键，微信读书弹窗里贴边的按钮会点不动
        moreContainer.addView(makeNote(TAPZONE_TIP));

        // 推荐设置（R34，assets/appreco.conf，和完整版同一份）：单应用在表里时一键套用 / 撤销，套用前的值存在本机（不上传）
        final List<String> recoLines = assetLines("appreco.conf");
        final String recoPkg = KfbBridge.getSingleApp(tzS);
        final Map<String, String> reco = MiniReco.rec(recoLines, recoPkg);
        if (!reco.isEmpty()) {
            final SharedPreferences rp = getSharedPreferences("appreco", MODE_PRIVATE);
            final TextView btnReco = recoTopBtn;
            final TextView txtReco = makeNote("");
            final Runnable showReco = new Runnable() {
                @Override
                public void run() {
                    Map<String, String> cur = MiniReco.cur(KfbBridge.readSettings());
                    cur.put("TAPZONE", String.valueOf(tapZoneCur));
                    cur.put("TAPZONE_SWAP", tapZoneSwap ? "1" : "0");
                    cur.put("TAPZONE_KEY", tapZoneVol ? "1" : "0");
                    boolean done = AppReco.applied(cur, reco);
                    String snap = rp.getString("snap_" + recoPkg, null);
                    if (snap != null && !done) { rp.edit().remove("snap_" + recoPkg).apply(); snap = null; }
                    // 已经是推荐值、也没有可撤销的快照：没事可做，按钮收起来
                    btnReco.setText(!done ? "推荐设置" : "撤销推荐");
                    btnReco.setVisibility(!done || snap != null ? View.VISIBLE : View.GONE);
                    String note = MiniReco.note(recoLines, recoPkg);
                    txtReco.setText("推荐：" + AppReco.summary(reco).replace(" · ", "、")
                            + (note != null && !done ? "（" + note + "）" : "")
                            + (!done ? "。要套用点面板顶部的“推荐设置”" : snap != null ? "。已套用，面板顶部“撤销推荐”可以恢复" : "。现在已是推荐设置"));
                }
            };
            final Runnable doReco = new Runnable() {
                @Override
                public void run() {
                    Map<String, String> cur = MiniReco.cur(KfbBridge.readSettings());
                    cur.put("TAPZONE", String.valueOf(tapZoneCur));
                    cur.put("TAPZONE_SWAP", tapZoneSwap ? "1" : "0");
                    cur.put("TAPZONE_KEY", tapZoneVol ? "1" : "0");
                    String snap = rp.getString("snap_" + recoPkg, null);
                    Map<String, String> next;
                    if (!AppReco.applied(cur, reco)) {
                        rp.edit().putString("snap_" + recoPkg, AppReco.snapshot(true, cur, reco.keySet())).commit();
                        next = AppReco.apply(cur, reco);
                        InkUi.toast(MiniPanelActivity.this, "已套用推荐设置。点面板顶部的“撤销推荐”可以恢复原样", false);
                    } else if (snap != null) {
                        rp.edit().remove("snap_" + recoPkg).commit();
                        next = AppReco.undo(cur, snap);
                        InkUi.toast(MiniPanelActivity.this, "已撤销推荐设置，恢复成套用前的样子", false);
                    } else {
                        return;
                    }
                    for (String k : MiniReco.KEYS) {
                        String nv = next.get(k);
                        if (nv != null && !nv.equals(cur.get(k))) KfbBridge.applySetting(k, nv);
                    }
                    tapZoneCur = setInt(next, "TAPZONE", 0);
                    tapZoneSwap = setInt(next, "TAPZONE_SWAP", 0) == 1;
                    tapZoneVol = setInt(next, "TAPZONE_KEY", 1) != 0;
                    btnTz.setText("点屏翻页：" + tapZoneName(tapZoneCur));
                    btnTzSwap.setText("左右对调：" + (tapZoneSwap ? "开" : "关"));
                    btnTzKey.setText("按键：" + (tapZoneVol ? "音量键" : "翻页键"));
                    showReco.run();
                }
            };
            btnReco.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    Map<String, String> cur = MiniReco.cur(KfbBridge.readSettings());
                    cur.put("TAPZONE", String.valueOf(tapZoneCur));
                    cur.put("TAPZONE_SWAP", tapZoneSwap ? "1" : "0");
                    cur.put("TAPZONE_KEY", tapZoneVol ? "1" : "0");
                    if (AppReco.applied(cur, reco)) {   // 撤销：恢复成套用前的值，随时能再套用，不用确认
                        doReco.run();
                        return;
                    }
                    // 套用前先确认（R59，#458：误点一下就改了点屏翻页）
                    String note = MiniReco.note(recoLines, recoPkg);
                    holdIdleWhile(new InkUi.Builder(MiniPanelActivity.this)
                            .title("套用推荐设置？")
                            .message("推荐：" + AppReco.summary(reco).replace(" · ", "、")
                                    + (note != null ? "\n" + note : "")
                                    + "\n\n套用后面板顶部会出现“撤销推荐”，点一下就恢复成现在的样子。")
                            .negative("取消", null)
                            .positive("套用", doReco)
                            .show());
                }
            });
            recoAfterTz = showReco;
            showReco.run();
            moreContainer.addView(txtReco);
        }

        // 阅读与耗电统计（功能清单 R16，反馈 #386）：读书时长按天 / 周、每小时掉电、休眠掉电。数据只在本机（ReadStats）
        LinearLayout statsRow = makeRow(dp(8));
        TextView btnStats = makeFlexButton("阅读与耗电统计", statsRow, 0);
        btnStats.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                showStats();
            }
        });
        // 顶部留白（#388 K8：微信读书首页、书架的搜索栏贴着屏幕顶）：宿主用 overscan 让出一截，MiniStub 的 TopGapService 盖白条
        try {
            topGapCur = Integer.parseInt(String.valueOf(KfbBridge.readSettings().get("TOPGAP")).trim());
        } catch (Throwable ignored) {
            topGapCur = 0;
        }
        btnTopGap = makeFlexButton("顶部留白：" + topGapName(topGapCur), statsRow, dp(8));
        btnTopGap.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                int next = TOPGAP_STEPS[0];
                for (int i = 0; i < TOPGAP_STEPS.length; i++) {
                    if (TOPGAP_STEPS[i] > topGapCur) { next = TOPGAP_STEPS[i]; break; }
                }
                topGapCur = next;
                KfbBridge.applySetting("TOPGAP", String.valueOf(next));
                btnTopGap.setText("顶部留白：" + topGapName(next));
            }
        });
        moreContainer.addView(statsRow);

        // 锁屏密码（反馈 #395）：从屏保醒来 / 从 Kindle 回来先输 4–6 位数字密码（PinLockService）
        LinearLayout pinRow = makeRow(dp(8));
        final boolean pinOn = PinLockService.store(this).enabled();
        makeFlexButton("锁屏密码：" + (pinOn ? "开" : "关"), pinRow, 0).setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                showPinSetup();
            }
        });
        // 显示大小（#414/#415/#416）：微信读书整体放大 / 缩小，关面板时自动重开微信读书
        try {
            appScaleCur = Integer.parseInt(String.valueOf(KfbBridge.readSettings().get("APP_SCALE")).trim());
        } catch (Throwable ignored) {
            appScaleCur = 0;
        }
        appScaleOpen = appScaleCur;
        btnAppScale = makeFlexButton("显示大小：" + appScaleName(appScaleCur), pinRow, dp(8));
        btnAppScale.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                int next = nextAppScale(appScaleCur);
                appScaleCur = next;
                KfbBridge.applySetting("APP_SCALE", String.valueOf(next));
                btnAppScale.setText("显示大小：" + appScaleName(next));
                String msg = next == appScaleOpen ? "显示大小没有变化"
                        : "显示大小：" + appScaleName(next) + "。关闭面板后微信读书会自动重开，重开后生效";
                if (txtDiagStatus != null) {
                    txtDiagStatus.setText(msg);
                    txtDiagStatus.setVisibility(View.VISIBLE);
                }
            }
        });
        moreContainer.addView(pinRow);

        // More Row C: One-Click Diagnostic Log Upload + Online Update Check + Cache Clean
        LinearLayout diagRow = makeRow(dp(8));
        btnUploadDiag = makeFlexButton("上传日志", diagRow, 0);
        btnUploadDiag.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                startDiagUpload();
            }
        });
        btnCheckUpdate = makeFlexButton("检查更新", diagRow, dp(8));
        btnCheckUpdate.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                startUpdateCheck();
            }
        });
        btnCleanCache = makeFlexButton("清理缓存", diagRow, dp(8));
        btnCleanCache.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                startCleanCache();
            }
        });
        // #418：重启 Mini（完整重启 Android 容器）。放在同一排、不另起一行（#419：面板别再变高）；点了先确认
        btnRestartMini = makeFlexButton("重启 Mini", diagRow, dp(8));
        btnRestartMini.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                confirmRestartMini();
            }
        });
        moreContainer.addView(diagRow);
        // More Row D: 卸载（FB-385：新固件装不了 KUAL；先选方式再确认，见 MiniUninstall）。
        // #406：原来是和“检查更新”一样的方框按钮、紧贴在它下面，容易误点。现在放在“更多设置”最底下，
        // 和上面的按钮拉开 UNINSTALL_GAP_DP，做成靠右的灰色小字（不加框），一眼看得出不是常用按钮。
        // #419：这一行只占一行小字的高度（上下各 UNINSTALL_PAD_DP），以前 36dp 间距 + 上 6 下 4 的内边距比原来的方框按钮还高，面板底下空一大块
        LinearLayout uninstallRow = makeRow(dp(UNINSTALL_GAP_DP));
        uninstallRow.setGravity(Gravity.RIGHT | Gravity.CENTER_VERTICAL);
        TextView btnUninstall = new TextView(this);
        btnUninstall.setText("卸载 Mini…");
        btnUninstall.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        btnUninstall.setTextColor(UNINSTALL_GRAY);
        btnUninstall.setTypeface(Typeface.DEFAULT);
        btnUninstall.setSingleLine(true);
        btnUninstall.setIncludeFontPadding(false);
        btnUninstall.setPadding(dp(10), dp(UNINSTALL_PAD_DP), dp(4), dp(UNINSTALL_PAD_DP));
        btnUninstall.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                MiniUninstall.show(MiniPanelActivity.this);
            }
        });
        uninstallRow.addView(btnUninstall, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        moreContainer.addView(uninstallRow);   // 必须是 moreContainer 的最后一行（tests/uninstall_entry_test.sh 查）
        card.addView(moreContainer);

        txtDiagStatus = new TextView(this);
        txtDiagStatus.setGravity(Gravity.CENTER);
        txtDiagStatus.setTextColor(Color.BLACK);
        txtDiagStatus.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        txtDiagStatus.setVisibility(View.GONE);
        LinearLayout.LayoutParams diagStatusLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        diagStatusLp.topMargin = dp(6);
        card.addView(txtDiagStatus, diagStatusLp);
        // 状态文字在卡片最底下：它出现 / 换行变高时卡片跟着变高，多出来的部分落在滚动区下沿外面——PW5 上“正在下载…”“已更新至…”
        // 下半截被切掉（走查 0.4.120）。它一显示或高度一变，就把滚动区滚到底（直接跳，不做动画）。
        txtDiagStatus.addOnLayoutChangeListener(new View.OnLayoutChangeListener() {
            @Override
            public void onLayoutChange(View v, int l, int t, int r, int b, int ol, int ot, int or, int ob) {
                if (v.getVisibility() != View.VISIBLE) return;
                if ((b - t) == (ob - ot) && t == ot) return;
                final ScrollView sc = panelScroller;
                if (sc == null) return;
                sc.post(new Runnable() {
                    @Override
                    public void run() {
                        View child = sc.getChildAt(0);
                        if (child == null) return;
                        int max = child.getHeight() - sc.getHeight();
                        if (max > 0 && sc.getScrollY() < max) sc.scrollTo(0, max);
                    }
                });
            }
        });

        // #419：“更多设置”展开后一屏放不下（PW5 / KO2 这类 1648–1680 高的屏，点屏翻页、推荐设置几行加进来以后，
        // 上传日志 / 检查更新 / 重启 / 卸载那几行落在屏幕外面、点不到）：卡片放进竖向 ScrollView，放不下时可以上下滑；
        // 放得下时 ScrollView 和卡片一样高，卡片下面空白处照旧点一下关面板
        // R59（#458）：GuardScrollView = ScrollView + 防误点（横 / 斜着划过、刚滚完就落下的手指，抬手不算点了按钮），见 TapGuard
        ScrollView scroller = new GuardScrollView(this);
        panelScroller = scroller;
        scroller.setVerticalScrollBarEnabled(true);
        scroller.setOverScrollMode(View.OVER_SCROLL_NEVER);
        scroller.setFillViewport(false);
        LinearLayout.LayoutParams innerLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        LinearLayout inner = new LinearLayout(this);
        inner.setOrientation(LinearLayout.VERTICAL);
        inner.setPadding(0, 0, 0, dp(8));
        inner.addView(card, innerLp);
        scroller.addView(inner, new ScrollView.LayoutParams(
                ScrollView.LayoutParams.MATCH_PARENT, ScrollView.LayoutParams.WRAP_CONTENT));
        FrameLayout.LayoutParams cardLp = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT);
        cardLp.gravity = Gravity.TOP;
        cardLp.leftMargin = dp(8);
        cardLp.rightMargin = dp(8);
        cardLp.topMargin = dp(8);
        backdrop.addView(scroller, cardLp);
        return backdrop;
    }

    /**
     * #406：卸载入口和上面一排按钮之间的距离（dp）、字色（中灰，墨水屏上看得清但明显比黑字弱）。
     * #419：间距 36 -> 14、上下内边距 6/4 -> 2：整行从约 62dp 缩到约 34dp（原来的方框按钮一排是 48dp），仍然比按钮之间的 8dp 宽得多、靠右小字。
     */
    static final int UNINSTALL_GAP_DP = 14;
    static final int UNINSTALL_PAD_DP = 2;
    static final int UNINSTALL_GRAY = 0xFF808080;

    static final String FONT_TIP = "系统字体：把 ttf / otf 字体放进 Kindle 存储的 veradroid-mini/fonts 或 fonts 文件夹，在这里选，重启 Mini 生效。"
            + "“补字”（推荐）外观不变，只补上显示不出来的特殊符号；“整体替换”把所有应用的字体换掉（中文字体只换汉字和中文标点，"
            + "西文字母和引号照旧）。换了开不了机会自动退回原样字体。";

    /** 系统字体选择框（#424）：候选来自宿主的 ctl/fonts（container.sh sysfont_list） */
    private void showFontPicker(final TextView btnFont, final String mode) {
        final List<SysFont.Entry> list = SysFont.parse(KfbBridge.readFonts());
        final String cur = SysFont.cur(KfbBridge.readSettings());
        if (list.isEmpty()) {
            holdIdleWhile(new InkUi.Builder(this)
                    .title("没有找到字体")
                    .message("用 USB 连电脑，把 ttf / otf 字体文件放进 Kindle 存储里的 veradroid-mini/fonts 文件夹"
                            + "（或 Kindle 自己的 fonts 文件夹），再回来点“系统字体”。\n\n"
                            + "要补特殊符号，推荐 Noto Sans Symbols 2、Noto Sans Math 这类开源符号字体；"
                            + "不支持可变字体（文件名常带 Variable / VF）。")
                    .positive("知道了", null)
                    .show());
            return;
        }
        int[] ck = new int[1];
        String[] items = SysFont.items(list, cur, ck);
        final boolean curBad = SysFont.bad(KfbBridge.readSettings());
        holdIdleWhile(new InkUi.Builder(this)
                .title("选择系统字体（" + SysFont.modeName(mode) + "）")
                .items(items, ck[0], new InkUi.OnPick() {
                    @Override
                    public void pick(int which) {
                        String path = which <= 0 ? "" : list.get(which - 1).path;
                        if (path.equals(cur) && !(curBad && !path.isEmpty())) return;   // 自动退回过的再选一次 = 再试（宿主清掉 sysfont.bad）
                        KfbBridge.applySetting("SYSTEM_FONT", path.isEmpty() ? "default" : path);
                        btnFont.setText(SysFont.pendingText(path));
                        askRestartForFont(path.isEmpty() ? "恢复成原样字体。"
                                : SysFont.MODE_REPLACE.equals(mode) ? "所有应用的默认字体换成 " + SysFont.fileName(path) + "（中文字体只换汉字和中文标点，西文和引号照旧）。"
                                : "补字：外观不变，原来显示不出来的字用 " + SysFont.fileName(path) + " 显示。");
                    }
                })
                .negative("取消", null)
                .show());
    }

    private MiniWifi wifiPicker;

    private void openWifiPicker() {
        if (wifiPicker == null) wifiPicker = new MiniWifi(this);
        loadState();   // 面板开着的这段时间里开关可能变了
        refreshUi();
        wifiPicker.open(wifiOn);
    }

    /** MiniWifi 替用户打开了 Wi-Fi：图标马上跟上，几秒内不被旧状态盖回去 */
    void wifiTurnedOn() { lastWifiSetAt = SystemClock.uptimeMillis(); wifiOn = true; refreshUi(); }

    /** 换了网络：重读状态，图标下面的网络名跟着变 */
    void wifiChanged() {
        handler.removeCallbacks(statusRefreshTask);
        handler.postDelayed(statusRefreshTask, 800L);
    }

    /** 弹框开着时面板不自动关（对话框里的点按不算面板的 onUserInteraction，45 秒一到连框带面板一起关掉）；框关了重新计时 */
    void holdIdleWhile(android.app.Dialog d) {
        if (d == null) return;
        handler.removeCallbacks(idleCloseTask);
        d.setOnDismissListener(new DialogInterface.OnDismissListener() {
            @Override
            public void onDismiss(DialogInterface di) { resetIdleClose(); }
        });
    }

    private void askRestartForFont(String what) {
        holdIdleWhile(new InkUi.Builder(this)
                .title("重启 Mini 后生效")
                .message(what + "\n\n字体要重启 Mini 才换得过来（大约半分钟，书架和登录不受影响）。"
                        + "万一带着这个字体连续两次没开机完成，会自动退回原样字体。")
                .negative("稍后", null)
                .positive("现在重启", new Runnable() {
                    @Override
                    public void run() {
                        if (txtDiagStatus != null) {
                            txtDiagStatus.setText("正在重启 Mini，请稍候…");
                            txtDiagStatus.setVisibility(View.VISIBLE);
                        }
                        KfbBridge.sendCmd("restart");
                    }
                })
                .show());
    }

    /** #418：重启 Mini = 宿主命令 restart（watchdog.sh do_restart：停掉 Android、不放出 Kindle 界面、重新冷启动）。先确认。 */
    private void confirmRestartMini() {
        new InkUi.Builder(this)
                .title("重启 Mini？")
                .message("会把 Android 完整关掉再重新打开，大约要半分钟，期间屏幕显示开机画面。\n\n"
                        + "微信读书的书架、登录和下载的书都不受影响。卡住、点不动、显示不对时可以试试。")
                .negative("取消", null)
                .positive("重启", new Runnable() {
                    @Override
                    public void run() {
                        if (txtDiagStatus != null) {
                            txtDiagStatus.setText("正在重启 Mini，请稍候…");
                            txtDiagStatus.setVisibility(View.VISIBLE);
                        }
                        KfbBridge.sendCmd("restart");
                    }
                })
                .show();
    }

    /** #675：书多的时候系统盘会自动扩大；删掉书以后，清理缓存时顺便问要不要把多占的地方还给 Kindle。没得还就不弹。 */
    private void offerGiveBack(final int mb) {
        if (mb <= 0 || isFinishing()) return;
        new InkUi.Builder(this)
                .title("把 " + mb + " MB 还给 Kindle？")
                .message("Mini 的存储空间以前自动扩大过，现在有 " + mb + " MB 用不上，可以还给 Kindle 书库。\n\n"
                        + "需要关掉 Android 整理几分钟，完成后自动重新打开；期间请不要关机。书架、登录和下载的书都会保留。")
                .negative("先不还", null)
                .positive("还给 Kindle", new Runnable() {
                    @Override
                    public void run() {
                        if (txtDiagStatus != null) {
                            txtDiagStatus.setText("正在整理存储空间，请稍候…");
                            txtDiagStatus.setVisibility(View.VISIBLE);
                        }
                        KfbBridge.sendCmd("mini-give-back");
                    }
                })
                .show();
    }

    private static final String PIN_HELP = "从 Kindle 屏保醒来、从 Kindle 回到 Mini、Mini 重新启动以后，都要先输入 4–6 位数字密码才能看到微信读书。"
            + "锁屏上的“回到 Kindle”不要密码（Kindle 自己的锁屏 / 家长控制照旧管 Kindle 那边）。\n\n"
            + "忘了密码：点“回到 Kindle”，用 USB 连电脑，在 Kindle 存储的 veradroid-mini 文件夹里放一个名为 reset-pin.txt 的文件（内容随意），"
            + "再进入 Mini（或从屏保醒来）就会清除；装了 KUAL 的也可以点“VeraDroid Mini - 清除 Android 锁屏密码”。";

    /** 锁屏密码设置：先关掉面板（键盘盖满全屏），再弹数字键盘 */
    private void showPinSetup() {
        final boolean on = PinLockService.store(this).enabled();
        final android.content.Context app = getApplicationContext();
        InkUi.Builder b = new InkUi.Builder(this).title("锁屏密码（" + (on ? "已开" : "未开") + "）").scrollable();
        if (on) {
            b.message(PIN_HELP)
             .negative("关闭密码", new Runnable() { @Override public void run() { closePanel(); PinLockService.setup(app, true); } })
             .positive("修改密码", new Runnable() { @Override public void run() { closePanel(); PinLockService.setup(app, false); } });
        } else {
            b.message(PIN_HELP)
             .negative("取消", null)
             .positive("设置密码", new Runnable() { @Override public void run() { closePanel(); PinLockService.setup(app, false); } });
        }
        b.show();
    }

    private void showStats() {
        String text = ReadStats.report(this, singleApp);
        // 看统计时面板别到 45 秒自己关掉（对话框上的点按不经过面板的 onUserInteraction），看完再重新计时
        handler.removeCallbacks(idleCloseTask);
        android.app.Dialog d = new InkUi.Builder(this)
                .title("阅读与耗电统计")
                .message(text)
                .scrollable()
                .positive("关闭", null)
                .show();
        if (d == null) {
            resetIdleClose();
            return;
        }
        d.setOnDismissListener(new android.content.DialogInterface.OnDismissListener() {
            @Override
            public void onDismiss(android.content.DialogInterface di) {
                if (!isFinishing()) resetIdleClose();
            }
        });
    }

    private void stepLight(int delta) {
        setLightLevel(lightLevel + delta);
    }

    private void setLightLevel(int val) {
        lightLevel = clampRange(val, 0, lightMax);
        lastLightSetAt = SystemClock.uptimeMillis();
        if (lightAuto) { lightAuto = false; lastLightAutoSetAt = lastLightSetAt; }
        KfbBridge.sendCmd("light " + lightLevel);
        refreshUi();
    }

    private void stepWarmth(int delta) {
        setWarmthLevel(warmthLevel + delta);
    }

    private void setWarmthLevel(int val) {
        warmthLevel = clampRange(val, 0, lightMax);
        lastWarmthSetAt = SystemClock.uptimeMillis();
        KfbBridge.sendCmd("warmth " + warmthLevel);
        refreshUi();
    }

    private boolean isSlowDevice() {
        try {
            android.app.ActivityManager am = (android.app.ActivityManager) getSystemService(ACTIVITY_SERVICE);
            android.app.ActivityManager.MemoryInfo mi = new android.app.ActivityManager.MemoryInfo();
            am.getMemoryInfo(mi);
            return mi.totalMem > 0 && mi.totalMem < 600L * 1024 * 1024;
        } catch (Throwable t) {
            return false;
        }
    }

    private void setSmoothMode(int mode) {
        smoothMode = mode;
        lastModeSetAt = SystemClock.uptimeMillis();
        KfbBridge.applySetting("KFB_SMOOTH", String.valueOf(mode));
        refreshUi();
    }

    private void stepContrast(float delta) {
        contrast = clampContrast(Math.round((contrast + delta) * 10f) / 10f);
        lastContrastSetAt = SystemClock.uptimeMillis();
        sContrastPending = contrast;
        sContrastPendingAt = lastContrastSetAt;
        contrastResent = false;
        KfbBridge.applySetting("KFB_CONTRAST", String.format(Locale.US, "%.1f", contrast));
        handler.removeCallbacks(contrastVerifyTask);
        handler.postDelayed(contrastVerifyTask, 6000L);
        refreshUi();
    }

    private void toggleInvert() {
        invertOn = !invertOn;
        lastInvertSetAt = SystemClock.uptimeMillis();
        KfbBridge.applySetting("KFB_INVERT", invertOn ? "1" : "0");
        refreshUi();
    }

    private void cycleAutoFlash() {
        int next = FLASH_PRESETS[0];
        for (int preset : FLASH_PRESETS) {
            if (preset > flashPages) {
                next = preset;
                break;
            }
        }
        flashPages = next;
        lastFlashSetAt = SystemClock.uptimeMillis();
        KfbBridge.applySetting("KFB_FLASH", String.valueOf(flashPages));
        refreshUi();
    }

    private void cycleRotate() {
        final int prev = rotateDeg;
        final String[] labels = { "竖屏 0°", "横屏 90°", "倒竖 180°", "反横 270°" };
        int curIdx = 0;
        for (int i = 0; i < ROTATE_PRESETS.length; i++) {
            if (ROTATE_PRESETS[i] == prev) {
                curIdx = i;
                break;
            }
        }
        final int prevF = prev;
        new InkUi.Builder(this)
                .title("选择屏幕方向")
                .items(labels, curIdx, new InkUi.OnPick() {
                    @Override
                    public void pick(int which) {
                        if (which < 0 || which >= ROTATE_PRESETS.length) return;
                        final int next = ROTATE_PRESETS[which];
                        if (next == prevF) return;
                        final boolean axisChanged = ((prevF % 180) != (next % 180));
                        final String label = formatRotateName(next);
                        if (axisChanged) {
                            new InkUi.Builder(MiniPanelActivity.this)
                                    .title("切换屏幕方向")
                                    .message("切换为「" + label + "」将重启 Mini（防误触确认），确定继续吗？")
                                    .negative("取消", null)
                                    .positive("确认切换", new Runnable() {
                                        @Override
                                        public void run() {
                                            applyRotate(next, true, label);
                                        }
                                    })
                                    .show();
                        } else {
                            applyRotate(next, false, label);
                        }
                    }
                })
                .negative("取消", null)
                .show();
    }

    private void applyRotate(int next, boolean axisChanged, String label) {
        rotateDeg = next;
        lastRotateSetAt = SystemClock.uptimeMillis();
        KfbBridge.applySetting("KFB_ROTATE", String.valueOf(rotateDeg));
        refreshUi();
        String msg = axisChanged
                ? ("正在切换为" + label + "并重启 Mini...")
                : ("已切换为" + label + "（即时生效）");
        if (txtDiagStatus != null) {
            txtDiagStatus.setText(msg);
            txtDiagStatus.setVisibility(View.VISIBLE);
        }
        InkUi.toast(this, msg, false);
    }

    private void startDiagUpload() {
        if (diagUploading) return;
        diagUploading = true;
        diagStartMtime = KfbBridge.getDiagResultMtime();
        diagPollAttempts = 0;
        if (btnUploadDiag != null) {
            btnUploadDiag.setText("正在上传日志...");
            styleButton(btnUploadDiag, true);
        }
        if (txtDiagStatus != null) {
            txtDiagStatus.setText("正在打包并上传诊断日志，请稍候...");
            txtDiagStatus.setVisibility(View.VISIBLE);
        }
        KfbBridge.sendCmd("diag");
        handler.removeCallbacks(diagPollTask);
        handler.postDelayed(diagPollTask, 1200L);
    }

    private void startUpdateCheck() {
        if (updateChecking) return;
        updateChecking = true;
        updateStartMtime = KfbBridge.getUpdateResultMtime();
        updatePollAttempts = 0;
        if (btnCheckUpdate != null) {
            btnCheckUpdate.setEnabled(false);
            btnCheckUpdate.setText("正在检查更新...");
            styleButton(btnCheckUpdate, true);
        }
        if (txtDiagStatus != null) {
            txtDiagStatus.setText("正在连接更新服务器，请稍候...");
            txtDiagStatus.setVisibility(View.VISIBLE);
        }
        KfbBridge.sendCmd("mini-update");
        handler.removeCallbacks(updatePollTask);
        handler.postDelayed(updatePollTask, 1000L);
    }

    private void startCleanCache() {
        if (cacheCleaning) return;
        cacheCleaning = true;
        cleanStartMtime = KfbBridge.getCleanResultMtime();
        cleanPollAttempts = 0;
        if (btnCleanCache != null) {
            btnCleanCache.setEnabled(false);
            btnCleanCache.setText("正在清理...");
            styleButton(btnCleanCache, true);
        }
        if (txtDiagStatus != null) {
            txtDiagStatus.setText("正在清理微信读书缓存（书架与登录不受影响）...");
            txtDiagStatus.setVisibility(View.VISIBLE);
        }
        KfbBridge.sendCmd("mini-clean-cache");
        handler.removeCallbacks(cleanPollTask);
        handler.postDelayed(cleanPollTask, 500L);
    }

    private void refreshUi() {
        if (txtTitle != null) {
            txtTitle.setText("VeraDroid Mini " + miniBuild + (turboOn ? " Turbo" : ""));
        }
        if (txtTurboStatus != null) {
            String memStr = (memFreeMb >= 0) ? String.valueOf(memFreeMb) : "--";
            String diskStr = (diskFreeMb >= 0) ? String.valueOf(diskFreeMb) : "--";
            txtTurboStatus.setText("VeraDroid Mini " + miniBuild + (turboOn ? " Turbo" : "")
                    + " · 可用内存 " + memStr + " MB · 剩余空间 " + diskStr + " MB");
        }
        String timeStr = new SimpleDateFormat("HH:mm", Locale.US).format(new Date());
        if (batteryPct >= 0) {
            txtBattery.setText(String.format(Locale.US, batteryCharging ? "%s · 充电中 %d%%" : "%s · 电量 %d%%", timeStr, batteryPct));
        } else {
            txtBattery.setText(timeStr + " · 电量 --%");
        }

        updatingSeekBars = true;
        try {
            lightRow.setVisibility(hasLight ? View.VISIBLE : View.GONE);
            if (seekLight.getMax() != lightMax) seekLight.setMax(lightMax);
            seekLight.setProgress(lightLevel);
            txtLight.setText(formatLightText(lightLevel, lightMax));

            lightAutoRow.setVisibility(hasLight && hasLightAuto ? View.VISIBLE : View.GONE);
            btnLightAuto.setText("自动亮度：" + (lightAuto ? "开" : "关"));
            styleButton(btnLightAuto, lightAuto);
            warmthRow.setVisibility(hasWarmth ? View.VISIBLE : View.GONE);
            if (seekWarmth.getMax() != lightMax) seekWarmth.setMax(lightMax);
            seekWarmth.setProgress(warmthLevel);
            txtWarmth.setText(formatWarmthText(warmthLevel, lightMax));
        } finally {
            updatingSeekBars = false;
        }

        styleButton(btnClearMode, smoothMode == 3);
        styleButton(btnBalancedMode, smoothMode == 2);
        styleButton(btnFastMode, smoothMode == 4 || smoothMode == 1);
        txtContrast.setText(String.format(Locale.US, "对比度 %.1f", contrast));
        // 快捷图标：开着的整圈涂黑，下面的字写当前状态
        btnInvert.setText(invertOn ? "夜间 开" : "夜间 关");
        icoInvert.setOn(invertOn);
        btnAutoFlash.setText(formatFlashText(flashPages));
        icoFlash.setOn(flashPages > 0);
        btnRotate.setText(formatRotateName(rotateDeg));
        icoRotate.setOn(rotateDeg != 0);
        if (!wifiOn) {
            btnWifi.setText("Wi-Fi 关");
        } else if (!wifiSsid.isEmpty()) {
            btnWifi.setText(wifiSsid);
        } else if (wifiConnected) {
            btnWifi.setText("已连接");
        } else {
            // 老固件（KPW2 等）读不到网络名和 IP：不能说“未连接”（群反馈：明明连着却显示未连接），只说开着
            btnWifi.setText("Wi-Fi 开");
        }
        icoWifi.setOn(wifiOn);
        if (btnDirectBoot != null) {
            btnDirectBoot.setText(directBoot ? "直进：开" : "直进：关");
            styleButton(btnDirectBoot, directBoot);
        }
        if (btnNativePanel != null) {
            btnNativePanel.setText(nativePanelOn ? "极速面板(0ms)：开" : "极速面板(0ms)：关");
            styleButton(btnNativePanel, nativePanelOn);
        }
        if (btnPanelLightStep != null) {
            btnPanelLightStep.setText("极速面板背光步进：±" + panelLightStep);
            styleButton(btnPanelLightStep, panelLightStep != 2);
        }
        if (btnAutoRotate != null) {
            btnAutoRotate.setText(autoRotate ? "重力：开" : "重力：关");
            styleButton(btnAutoRotate, autoRotate);
        }
        if (btnAnim != null) {
            btnAnim.setText(animMode == 0 ? "翻页动画：关" : animMode == 1 ? "翻页动画：跟手" : animMode == 7 ? "翻页动画：单手" : "翻页动画：开");
            styleButton(btnAnim, animMode != 0);
        }
        if (btnWereadCover != null) {
            btnWereadCover.setText(wereadCoverOn ? "封面屏保：开" : "封面屏保：关");
            styleButton(btnWereadCover, wereadCoverOn);
        }
        if (btnClock != null) {
            btnClock.setText(clockOverlayOn ? "阅读时显示时间电量：开" : "阅读时显示时间电量：关");
            styleButton(btnClock, clockOverlayOn);
        }
        if (btnSaverTrans != null) {
            btnSaverTrans.setText(saverTransOn ? "透明屏保：开" : "透明屏保：关");
            styleButton(btnSaverTrans, saverTransOn);
        }
        if (btnPageKeysSwap != null) {
            btnPageKeysSwap.setText(pageKeysSwap ? "翻页键 / 蓝牙翻页器：对调" : "翻页键 / 蓝牙翻页器：默认");
            styleButton(btnPageKeysSwap, pageKeysSwap);
        }
    }

    private static String formatLightText(int level, int max) {
        if (level <= 0) return String.format(Locale.US, "背光 关闭 (0/%d)", max);
        return String.format(Locale.US, "背光 %d/%d", level, max);
    }

    private static String formatWarmthText(int level, int max) {
        return String.format(Locale.US, "暖光 %d/%d", level, max);
    }

    private static String formatFlashText(int pages) {
        if (pages <= 0) return "全刷 关";
        if (pages == 1) return "每页全刷";
        return "每 " + pages + " 页全刷";
    }

    private static String formatRotateName(int deg) {
        switch (deg) {
            case 90: return "横屏";
            case 180: return "倒置";
            case 270: return "反横";
            default: return "竖屏";
        }
    }

    private TextView makeNote(String text) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextColor(Color.BLACK);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(4);
        tv.setLayoutParams(lp);
        return tv;
    }

    private List<String> assetLines(String name) {
        List<String> out = new ArrayList<String>();
        try {
            BufferedReader r = new BufferedReader(new InputStreamReader(getAssets().open(name), "UTF-8"));
            try { String l; while ((l = r.readLine()) != null && out.size() < 400) out.add(l); } finally { r.close(); }
        } catch (Exception ignored) { }
        return out;
    }

    private LinearLayout makeRow(int topMargin) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = topMargin;
        row.setLayoutParams(lp);
        return row;
    }

    private TextView makeFlexButton(String text, LinearLayout parent, int leftMargin) {
        TextView tv = makeButton(text, false);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        lp.leftMargin = leftMargin;
        parent.addView(tv, lp);
        return tv;
    }

    /** #430：一个快捷开关 = 圆形图标（52dp，整列都能点）+ 下面一行状态字。返回那行字，refreshUi 往里写状态。 */
    private TextView addQuick(LinearLayout row, QuickIcon icon, String label, View.OnClickListener l) {
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setGravity(Gravity.CENTER_HORIZONTAL);
        col.setPadding(0, dp(2), 0, dp(2));
        col.setClickable(true);
        col.setOnClickListener(l);
        col.addView(icon, new LinearLayout.LayoutParams(dp(52), dp(52)));
        TextView tv = new TextView(this);
        tv.setText(label);
        tv.setGravity(Gravity.CENTER);
        tv.setTextColor(Color.BLACK);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        tv.setSingleLine(true);
        tv.setEllipsize(android.text.TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        tlp.topMargin = dp(4);
        col.addView(tv, tlp);
        row.addView(col, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));
        return tv;
    }

    /** #430：背光 / 暖光两头的 − / + 方键：44dp 见方，字大，不再写“背光 -”。 */
    private TextView makeStepButton(String text) {
        TextView tv = makeButton(text, false);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
        tv.setPadding(0, 0, 0, 0);
        tv.setMinimumWidth(dp(44));
        tv.setMinimumHeight(dp(44));
        tv.setLayoutParams(new LinearLayout.LayoutParams(dp(44), dp(44)));
        return tv;
    }

    /** 分组之间的细线（1 像素，和卡片框线区分开）。 */
    private View makeRule() {
        View v = new View(this);
        v.setBackgroundColor(Color.BLACK);
        return v;
    }

    private LinearLayout.LayoutParams ruleParams(int topMargin) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 1);
        lp.topMargin = topMargin;
        return lp;
    }

    private TextView makeButton(String text, boolean active) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setGravity(Gravity.CENTER);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setSingleLine(true);
        tv.setEllipsize(android.text.TextUtils.TruncateAt.END);
        tv.setMinimumHeight(dp(40));
        tv.setPadding(dp(6), dp(9), dp(6), dp(9));
        styleButton(tv, active);
        return tv;
    }

    private void styleButton(TextView tv, boolean active) {
        tv.setTextColor(active ? Color.WHITE : Color.BLACK);
        GradientDrawable bg = new GradientDrawable();
        bg.setCornerRadius(dp(10));   // 和完整版桌面同一套：圆角细框
        bg.setColor(active ? Color.BLACK : Color.WHITE);
        bg.setStroke(dp(2), Color.BLACK);
        bg.setCornerRadius(dp(6));
        tv.setBackground(bg);
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }

    private static int parseInt(String s, int fallback) {
        if (s == null) return fallback;
        try { return Integer.parseInt(s.trim()); } catch (Exception e) { return fallback; }
    }

    private static float parseFloat(String s, float fallback) {
        if (s == null) return fallback;
        try { return Float.parseFloat(s.trim()); } catch (Exception e) { return fallback; }
    }

    private static int clampRange(int v, int lo, int hi) {
        if (v < lo) return lo;
        if (v > hi) return hi;
        return v;
    }

    private static float clampContrast(float v) {
        if (v < 1.0f) return 1.0f;
        if (v > 2.5f) return 2.5f;
        return v;
    }

    private static String readFirstLine(String path) {
        java.io.BufferedReader br = null;
        try {
            br = new java.io.BufferedReader(new java.io.FileReader(path));
            String line = br.readLine();
            return line != null ? line.trim() : null;
        } catch (Exception e) {
            return null;
        } finally {
            if (br != null) {
                try { br.close(); } catch (Exception ignored) {}
            }
        }
    }
}
