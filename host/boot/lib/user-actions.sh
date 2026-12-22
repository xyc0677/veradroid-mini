#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 用户手势动作：action.sh 的 run_action 收到 user.<名字> 时调用这里。
#
# 名字只接受字母、数字、下划线和连字符，脚本固定为
#   ${VD_ACTIONS_DIR:-$VD/actions.d}/<名字>.sh
# 不搜索 PATH，也不把动作名拼进 shell 命令。脚本放在 boot/ 之外，
# 这样 OTA 替换 boot/ 时不会把用户脚本一起删掉。
#
# 脚本在独立的后台子 shell 中 source：$1 是完整的 user.<名字>，可以调用
# action.sh 已经定义好的 send / badge / hint，并读取 POS、VD、SYS、X、W、AL。
# 后台运行保证慢脚本不堵住手势分派；脚本里的 exit 只结束它自己的子 shell。

user_action_run() {
    _ua_name=${1-}
    case "$_ua_name" in
        user.*) _ua_name=${_ua_name#user.} ;;
        *) return 1 ;;
    esac
    case "$_ua_name" in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    _ua_file=${VD_ACTIONS_DIR:-$VD/actions.d}/$_ua_name.sh
    [ -f "$_ua_file" ] && [ -r "$_ua_file" ] || return 1
    ( set -- "user.$_ua_name"; . "$_ua_file" ) </dev/null >/dev/null 2>&1 &
    return 0
}
