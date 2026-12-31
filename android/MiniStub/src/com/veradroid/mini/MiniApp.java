// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.app.Application;

/** 进程一起来就开始看 /dev/kfb/ctl/act.panel（PanelTrigger：宿主不起 am 就能打开完整面板）和最前面的界面（ReaderWatch）。 */
public class MiniApp extends Application {
    @Override
    public void onCreate() {
        super.onCreate();
        PanelTrigger.start(this);
        ReaderWatch.start(this);    // 点屏幕两侧翻页只在阅读页生效（#645）
    }
}
