// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.app.Activity;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import java.io.File;

/**
 * 面板“更多设置”里的“卸载 Mini…”（FB-385 / FB-372：新固件装不了 KUAL，书库里也没有卸载入口）。
 * 两步：先选方式（保留微信读书的书和账号 / 全部删除），再在第二个对话框里确认，点了确认才发给宿主。
 * 宿主那边：webadmin.sh wa_do uninstall [purge] → cmd.sh uninstall → boot/uninstall.sh（purge = VD_PURGE=1）。
 */
final class MiniUninstall {
    private static final String FAIL_MSG = "VeraDroid 没有收到卸载请求：请重启 Kindle 后再试，或用电脑助手放卸载入口";

    private MiniUninstall() {}

    static void show(final Activity a) {
        new InkUi.Builder(a)
                .title("卸载 VeraDroid Mini")
                .items(new String[] {
                        "卸载，保留微信读书的书和账号（重新安装时自动放回）",
                        "全部删除（连微信读书的书、账号和设置一起删，找不回来）"
                }, -1, new InkUi.OnPick() {
                    @Override
                    public void pick(int which) {
                        confirm(a, which == 1);
                    }
                })
                .negative("取消", null)
                .show();
    }

    private static void confirm(final Activity a, final boolean purge) {
        String msg = purge
                ? "将删除 VeraDroid Mini 和微信读书里的全部数据（下载的书、账号、设置），删了找不回来。\n\nKindle 自己的书不会动。卸载完成后屏幕回到 Kindle。"
                : "将删除 VeraDroid Mini 程序和系统盘；微信读书下载的书和账号留在 veradroid-mini/backup 里，重新安装时放回去。\n\nKindle 自己的书不会动。卸载完成后屏幕回到 Kindle。";
        new InkUi.Builder(a)
                .title(purge ? "确认全部删除？" : "确认卸载？")
                .message(msg)
                .destructive()   // #406：右边实心主按钮 = 取消（默认焦点），卸载在左边灰字弱化
                .negative("取消", null)
                .positive(purge ? "全部删除" : "卸载", new Runnable() {
                    @Override
                    public void run() {
                        final File req = HostReq.send(a, purge ? "uninstall purge" : "uninstall");
                        if (req == null) {
                            InkUi.toast(a, FAIL_MSG, true);
                            return;
                        }
                        InkUi.toast(a, "正在卸载 VeraDroid Mini，完成后回到 Kindle…", true);
                        // 宿主读到请求就会删掉它；8 秒后还在 = 宿主没收到（命令通道没在听），撤回请求并如实说
                        final Context app = a.getApplicationContext();
                        new Handler(Looper.getMainLooper()).postDelayed(new Runnable() {
                            @Override
                            public void run() {
                                if (req.exists() && req.delete()) InkUi.toast(app, FAIL_MSG, true);
                            }
                        }, 8000L);
                    }
                })
                .show();
    }
}
