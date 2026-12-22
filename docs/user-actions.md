# 用户手势动作（`user.<名字>`）

`action.sh` 的手势动作除了内置白名单和 `app.<包名>`，还支持放在用户目录里的脚本。它不需要修改或替换 `action.sh`，刷新 OTA 也不会被 `boot/` 的替换带走。

## 用法

1. 在 `$VD/actions.d/` 放一个可读的 `<名字>.sh`。`$VD` 默认是 `/mnt/base-us/veradroid-mini`，在文件管理器里通常是 `/mnt/us/veradroid-mini`；目录不存在就自己创建。
2. 在 `settings.conf`（或 `mini-config.conf`）把手势绑到 `user.<名字>`，例如 `G_TL=user.myactions`。四角长按、双指轻点/长按、底边分段等能绑普通动作名的配置都适用。

`<名字>` 只能含 ASCII 字母、数字、下划线和连字符；不会按 `PATH` 搜命令。`user.myactions` 只加载 `actions.d/myactions.sh`。

```sh
mkdir -p /mnt/us/veradroid-mini/actions.d
cat > /mnt/us/veradroid-mini/actions.d/hello.sh <<'EOF'
echo "[$(date +%T)] hello: $1" >> "$AL"
badge 1500 "$POS" home "HELLO|你好"
EOF
```

这是 `tests/user_actions_test.sh` 风格的例子；`badge` 的图标和文字字库见 `docs/gesture-hint.md`。示例不需要可执行位，`sh action.sh` 会 `source` 它。

## 脚本能拿到什么

脚本在一个**独立的后台子 shell**里执行，因此慢脚本（比如等网络或下载完成）不会阻塞后续手势分派。`exit` 只结束这个子 shell，不会结束 `action.sh` 或调用者。

- `$1`：完整动作名，如 `user.hello`。
- 环境：`VD`、`SYS`、`W`、`X`、`AL`、`POS`（本次手势位置，如 `tl` / `tr` / `bl` / `br` / `t`）。`POS` 由触发的手势决定。
- 当前可用的辅助函数：`send <宿主命令>`、`badge <毫秒> <位置> <图标> <文字>`、`hint <图标> <文字>`。它们和内置动作使用同一套 FIFO/显示桥协议；`GESTURE_HINT=off` 等手势提示设置对 `hint` 生效。

脚本的 stdin 是 `/dev/null`，stdout/stderr 被丢弃；要留日志请自己写到 `$AL` 或 `$VD/logs/`。需要长期运行的子进程请重定向标准输入输出并自行收尾。

## 边界

- **仅调用可信脚本。** 这不是沙箱：脚本以 `action.sh` 的权限（root）运行，能读取和修改设备。`actions.d` 及其中的脚本必须只允许可信用户/进程写入；不要从应用可写的目录直接加载脚本。
- 动作名不做通配符匹配；非法名字和不存在的脚本直接忽略（`run_action` 不报错，终端不会有提示）。
- 脚本目录默认在 `boot/` 之外，OTA 替换 `boot/` 不会删除它；`boot/lib/user-actions.sh` 本身仍随系统更新。需要临时用别的目录可在配置或环境里设 `VD_ACTIONS_DIR`（只建议可信路径）。
- 用户脚本和上游共享 `send`/`badge`/`hint` 的当前实现；这些辅助函数若未来重构，会尽量保持这里的调用约定。
