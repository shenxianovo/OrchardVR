#!/bin/bash
# 一条命令跑 demo：构建 Mac 发送端和 Quest 应用，装到 USB 连接的 Quest，打通端口，启动两端。
# Ctrl-C 结束发送端。
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk}
export ANDROID_HOME=${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}

(cd "$root/mac" && swift build -c release)
(cd "$root/quest" && ./gradlew -q assembleDebug)

adb get-state >/dev/null
adb install -r "$root/quest/build/outputs/apk/debug/quest-debug.apk" >/dev/null
adb reverse tcp:47380 tcp:47380
adb shell am start -n dev.questwindows/.WorkspaceActivity >/dev/null

echo "戴上头显：Quest Windows 已打开，在列表里点窗口开面板。日志：adb logcat -s QW:I"
exec "$root/mac/.build/release/qw-sender"
