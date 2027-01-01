package com.veradroid.mini;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.File;

public class InstallPromptActivity extends Activity implements View.OnClickListener {
    static final String EXTRA_PKG = "pkg";
    private static final long POLL_INTERVAL_MS = 2000L;
    private static final String INSTALLING_FLAG_PATH = "/dev/kfb/ctl/installing.apk";
    private static final String STAGING_APK_PATH = "/data/local/tmp/vdinst.apk";
    /** 宿主写的：上一次没装上的原因（afterboot.sh inst_err），一行。 */
    private static final String INSTALL_ERR_PATH = "/dev/kfb/ctl/install.err";

    /** 宿主写的：联网下载微信读书的进度 / 失败原因（mini-update.sh weread_fetch），一行 RUN|… 或 ERR|…。 */
    private static final String DOWNLOAD_PATH = "/dev/kfb/ctl/weread.dl";
    private static final long DOWNLOAD_STALE_MS = 90000L;

    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private String mTargetPkg;
    private TextView mHeadingView;
    private TextView mBodyView;
    private TextView mDownloadBtn, mRetryBtn;
    private String mShown;
    private long mAskedAt;

    private final Runnable mPollRunnable = new Runnable() {
        @Override
        public void run() {
            if (isFinishing()) return;
            if (!updateState()) {
                mHandler.postDelayed(this, POLL_INTERVAL_MS);
            }
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        mTargetPkg = resolveTargetPkg(getIntent());

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setGravity(Gravity.CENTER);
        root.setBackgroundColor(Color.WHITE);
        int pad = dp(32);
        root.setPadding(pad, pad, pad, pad);

        mHeadingView = new TextView(this);
        mHeadingView.setTextColor(Color.BLACK);
        mHeadingView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 24);
        mHeadingView.setTypeface(Typeface.DEFAULT_BOLD);
        mHeadingView.setGravity(Gravity.CENTER);
        root.addView(mHeadingView);

        mBodyView = new TextView(this);
        mBodyView.setTextColor(Color.BLACK);
        mBodyView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
        mBodyView.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams msgLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        msgLp.topMargin = dp(20);
        root.addView(mBodyView, msgLp);

        LinearLayout btnRow = new LinearLayout(this);
        btnRow.setOrientation(LinearLayout.HORIZONTAL);
        btnRow.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams rowLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        rowLp.topMargin = dp(28);

        TextView btnPanel = makeBtn("打开控制面板", false);
        btnPanel.setOnClickListener(this);
        btnRow.addView(btnPanel);

        mRetryBtn = makeBtn("重新检测", false);
        LinearLayout.LayoutParams retryLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        retryLp.leftMargin = dp(16);
        mRetryBtn.setOnClickListener(this);
        btnRow.addView(mRetryBtn, retryLp);

        mDownloadBtn = makeBtn("联网下载微信读书", true);
        LinearLayout.LayoutParams dlLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        dlLp.topMargin = dp(28);
        mDownloadBtn.setOnClickListener(this);
        root.addView(mDownloadBtn, dlLp);
        root.addView(btnRow, rowLp);
        setContentView(root);
        updateState();
    }

    @Override
    public void onClick(View v) {
        if (v == mDownloadBtn) {
            KfbBridge.sendCmd("weread_fetch");
            mAskedAt = android.os.SystemClock.elapsedRealtime();
            show("正在下载微信读书...", "正在连接下载服务器…", false);
            mHandler.removeCallbacks(mPollRunnable);
            mHandler.postDelayed(mPollRunnable, 3000L);
        } else if (v == mRetryBtn) {
            KfbBridge.sendCmd("rescan_apks");
            show("正在重新检测安装包...", "请稍候…", false);
            mHandler.removeCallbacks(mPollRunnable);
            mHandler.postDelayed(mPollRunnable, 2000L);
        } else {
            startActivity(new Intent(this, MiniPanelActivity.class));
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        mTargetPkg = resolveTargetPkg(intent);
        updateState();
    }

    @Override
    protected void onResume() {
        super.onResume();
        TapZones.cover("install", true);
        mHandler.removeCallbacks(mPollRunnable);
        if (!updateState()) {
            mHandler.postDelayed(mPollRunnable, POLL_INTERVAL_MS);
        }
    }

    @Override
    protected void onPause() {
        TapZones.cover("install", false);
        mHandler.removeCallbacks(mPollRunnable);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        mHandler.removeCallbacks(mPollRunnable);
        super.onDestroy();
    }

    private String resolveTargetPkg(Intent intent) {
        String pkg = intent != null ? intent.getStringExtra(EXTRA_PKG) : null;
        if (pkg == null || pkg.trim().isEmpty()) {
            pkg = KfbBridge.getSingleApp(KfbBridge.readSettings());
        }
        return pkg;
    }

    private static String installError() {
        return firstLine(INSTALL_ERR_PATH);
    }

    private static String firstLine(String path) {
        java.io.BufferedReader r = null;
        try {
            r = new java.io.BufferedReader(new java.io.InputStreamReader(new java.io.FileInputStream(path), "UTF-8"));
            String s = r.readLine();
            return s == null || s.trim().isEmpty() ? null : s.trim();
        } catch (Exception e) {
            return null;
        } finally {
            if (r != null) try { r.close(); } catch (Exception ignored) { }
        }
    }

    private boolean isInstallingInBackground() {
        return new File(INSTALLING_FLAG_PATH).exists()
                || new File(STAGING_APK_PATH).exists();
    }

    /** 装好以后，宿主还要把编好的代码放进去才清掉“正在安装”标记：等它（最多 90 秒），不然第一次用全程是没编译的代码。 */
    private static final long SEED_WAIT_MS = 90000L;
    private long mReadyAt;

    static boolean waitForSeed(long readyAt, long now, boolean flag) {
        return flag && readyAt > 0 && now >= readyAt && now - readyAt < SEED_WAIT_MS;
    }

    private boolean tryLaunchTarget() {
        try {
            Intent launch = getPackageManager().getLaunchIntentForPackage(mTargetPkg);
            if (launch != null) {
                long now = android.os.SystemClock.elapsedRealtime();
                if (mReadyAt == 0) mReadyAt = now;
                if (waitForSeed(mReadyAt, now, new File(INSTALLING_FLAG_PATH).exists())) return false;
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                        | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
                        | Intent.FLAG_ACTIVITY_NO_ANIMATION);
                startActivity(launch);
                overridePendingTransition(0, 0);
                finish();
                return true;
            }
        } catch (Exception ignored) {
        }
        return false;
    }

    private static final String INSTALLING_TEXT = "已检测到微信读书安装包，正在后台自动安装与编译优化（老机型首次约需 1–3 分钟）。安装完成后将自动进入阅读界面，请耐心等待，切勿断电或重启。";

    /** 内容没变就不重设文字：墨水屏上每两秒重画一次会一直闪。 */
    private void show(String heading, String body, boolean canDownload) {
        boolean weread = mTargetPkg != null && mTargetPkg.startsWith("com.tencent.weread");
        String key = heading + "\n" + body + "\n" + canDownload + weread;
        if (key.equals(mShown)) return;
        mShown = key;
        mHeadingView.setText(heading);
        mBodyView.setText(body);
        mDownloadBtn.setVisibility(canDownload && weread ? View.VISIBLE : View.GONE);
    }

    /** 宿主写的下载状态；RUN 超过 90 秒没更新就当它已经停了。 */
    private static String download() {
        File f = new File(DOWNLOAD_PATH);
        String s = firstLine(DOWNLOAD_PATH);
        if (s != null && s.startsWith("RUN|") && Math.abs(System.currentTimeMillis() - f.lastModified()) > DOWNLOAD_STALE_MS) return null;
        return s;
    }

    private boolean updateState() {
        if (isFinishing()) return true;
        if (tryLaunchTarget()) {
            return true;
        }
        String dl = isInstallingInBackground() ? null : download();
        if (isInstallingInBackground()) {
            show("正在安装微信读书...", INSTALLING_TEXT, false);
        } else if (dl != null && dl.startsWith("RUN|")) {
            show("正在下载微信读书...", dl.substring(4) + "\n\n下载完会自动安装，请保持 Wi-Fi 连接。", false);
        } else if (mAskedAt != 0 && dl == null && android.os.SystemClock.elapsedRealtime() - mAskedAt < 15000L) {
            return false;   // 刚点了下载，宿主还没来得及写进度
        } else if (dl != null && dl.startsWith("ERR|")) {
            show("微信读书没有下载成功", "原因：" + dl.substring(4) + "\n\n可以再点一次「联网下载微信读书」。", true);
        } else if (installError() != null) {
            show("微信读书没有装上", "原因：" + installError() + "\n\n要换安装包，把新的 APK 放入 Kindle 的 veradroid-mini/apks 文件夹，再点「重新检测」。", true);
        } else {
            show("还没有装微信读书", "连上 Wi-Fi 后点「联网下载微信读书」（约 37 MB），会自动装好。\n\n也可以用数据线把安装包放进 Kindle 的 veradroid-mini/apks 文件夹，再点「重新检测」。", true);
        }
        return false;
    }

    private TextView makeBtn(String label, boolean primary) {
        TextView tv = new TextView(this);
        tv.setText(label);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setTextColor(primary ? Color.WHITE : Color.BLACK);
        tv.setPadding(dp(20), dp(12), dp(20), dp(12));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(primary ? Color.BLACK : Color.WHITE);
        bg.setStroke(dp(2), Color.BLACK);
        bg.setCornerRadius(dp(4));
        tv.setBackground(bg);
        return tv;
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
