#!/bin/bash
set -euo pipefail
trap 'echo "配置未完成。请检查上方错误后重试。"' ERR
export ANDROID_HOME="${1:-$HOME/Library/Android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
echo "青屿 · 配置 Android 15 ARM64"
echo "SDK 位置 $ANDROID_HOME"
echo "将下载 Android 模拟器、ADB 和系统镜像，请预留至少 10 GB 可用空间。"
[[ "$(uname -m)" == arm64 ]] || { echo "请在 Apple Silicon 原生终端中运行。"; exit 1; }
for jdk in "/Applications/Android Studio.app/Contents/jbr/Contents/Home" "$HOME/.local/share/mise/installs/java/corretto-17" "$(/usr/libexec/java_home -v '17+' 2>/dev/null || true)" "${JAVA_HOME:-}"; do
    if [[ -x "$jdk/bin/java" ]]; then
        export JAVA_HOME="$jdk"
        break
    fi
done
if [[ ! -x "${JAVA_HOME:-}/bin/java" ]]; then
    echo "请先安装 JDK 17 或 Android Studio。"
    exit 1
fi
"$JAVA_HOME/bin/java" -version
manager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
if [[ ! -x "$manager" ]]; then
    for tool in "$ANDROID_HOME"/cmdline-tools/*/bin/sdkmanager; do
        if [[ -x "$tool" ]]; then manager="$tool"; break; fi
    done
fi
if [[ ! -x "$manager" ]]; then
    echo "请在 Android 官网下载 Command line tools only 的 Mac ARM 版 ZIP。"
    echo "下载后返回终端，按回车选择压缩包。"
    open 'https://developer.android.com/studio#command-tools'
    read -r
    archive="$(osascript -e 'POSIX path of (choose file with prompt "选择 Google 官方 commandlinetools-mac ZIP" of type {"public.zip-archive"})')"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    ditto -x -k "$archive" "$tmp"
    [[ -f "$tmp/cmdline-tools/bin/sdkmanager" ]] || { echo "压缩包中缺少 sdkmanager"; exit 1; }
    mkdir -p "$ANDROID_HOME/cmdline-tools"
    [[ ! -e "$ANDROID_HOME/cmdline-tools/latest" ]] || { echo "latest 目录已存在，请检查环境，不会覆盖现有目录。"; exit 1; }
    mv "$tmp/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
    chmod +x "$ANDROID_HOME"/cmdline-tools/latest/bin/*
fi
if [[ -f "$ANDROID_HOME/system-images/android-35/default/arm64-v8a/system.img" || -f "$ANDROID_HOME/system-images/android-35/google_apis/arm64-v8a/system.img" ]]; then
    "$manager" --sdk_root="$ANDROID_HOME" "platform-tools" "emulator"
else
    "$manager" --sdk_root="$ANDROID_HOME" "platform-tools" "emulator" "system-images;android-35;default;arm64-v8a"
fi
[[ -x "$ANDROID_HOME/platform-tools/adb" && -x "$ANDROID_HOME/emulator/emulator" && ( -f "$ANDROID_HOME/system-images/android-35/default/arm64-v8a/system.img" || -f "$ANDROID_HOME/system-images/android-35/google_apis/arm64-v8a/system.img" ) ]] || { echo "组件不完整，请检查网络和授权状态。"; exit 1; }
echo "配置完成。请回到青屿刷新并创建设备。"
