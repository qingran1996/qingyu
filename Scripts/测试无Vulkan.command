#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
emulator="$sdk/emulator/emulator"
[[ -x "$emulator" ]] || { echo "未找到 Android Emulator"; exit 1; }
avd="${1:-$("$emulator" -list-avds | head -1)}"
[[ -n "$avd" ]] || { echo "未找到任何虚拟设备。用法: $0 [设备名称]"; exit 1; }
if ! "$emulator" -list-avds | grep -Fx "$avd" >/dev/null; then
    echo "找不到虚拟设备 $avd，请检查 SDK 和设备目录。"
    exit 1
fi
for info in "$HOME"/Library/Caches/TemporaryItems/avd/running/pid_*.ini; do
    [[ -f "$info" ]] || continue
    pid="${info##*/pid_}"
    pid="${pid%.ini}"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && grep -Eq "^avd.name[[:space:]]*=[[:space:]]*${avd}[[:space:]]*$" "$info"; then
        echo "$avd 仍在运行。请先正常关闭模拟器窗口，等待退出后重试。"
        exit 1
    fi
done
port=""
for ((candidate=5560; candidate<=5584; candidate+=2)); do
    if ! /usr/sbin/lsof -nP -iTCP:"$candidate-$((candidate+1))" >/dev/null; then
        port="$candidate"
        break
    fi
done
[[ -n "$port" ]] || { echo "没有可用端口"; exit 1; }
mkdir -p .diagnostics
report="$(mktemp .diagnostics/host-no-vulkan.XXXXXX)"
echo "本次启动使用 SwiftShader，申请关闭 Android 侧的 Vulkan，不读写快速启动快照。"
echo "请保持终端打开并观察应用画面渲染。图形日志将保存到 $PWD/$report"
"$emulator" -avd "$avd" -port "$port" -gpu swiftshader -no-snapshot -feature -Vulkan 2>&1 |
LC_ALL=C awk -v report="$report" '
{
    line=tolower($0)
    if (line ~ /adb public key|adb.pubkey|https?:|token|password|cookie|authorization|sessionid|openid|secret|bearer/) next
    if (line !~ /gpu|gles|opengl|vulkan|swiftshader|graphics adapter|shader|egl|colorbuffer|color buffer|texture|framebuffer|gfxstream|boot completed|error|fatal|panic|failed|not supported/) next
    key=line
    gsub(/[0-9]+/, "N", key)
    if (++seen[key]>5 || ++count>500) next
    print substr($0,1,600) >> report
    fflush(report)
    if (line ~ /graphics adapter|boot completed|fatal|panic|error|vulkan_mode_selected/) {print; fflush()}
}'
