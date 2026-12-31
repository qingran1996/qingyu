#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
umask 077
adb="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
target_avd="${1:-}"
target_pkg="${2:-}"
serial=""
for candidate in $("$adb" devices | awk '$1 ~ /^emulator-[0-9]+$/ && $2=="device" {print $1}'); do
    name="$("$adb" -s "$candidate" emu avd name 2>/dev/null | tr -d '\r' | head -1)"
    if [[ -n "$target_avd" && "$name" != "$target_avd" ]]; then continue; fi
    guest="$("$adb" -s "$candidate" shell getprop ro.boot.qemu.avd_name | tr -d '\r')"
    if [[ "$guest" == "$name" && -n "$name" ]]; then
        target_avd="$name"
        serial="$candidate"
        break
    fi
done
[[ -n "$serial" ]] || { echo "未找到匹配的运行中模拟器设备。用法: $0 [设备名称] [应用包名]"; exit 1; }
device() { "$adb" -s "$serial" "$@"; }
check_device() {
    [[ "$(device shell getprop ro.boot.qemu.avd_name | tr -d '\r')" == "$target_avd" ]] || { echo "连接已变化"; exit 1; }
}
check_device
if [[ -z "$target_pkg" ]]; then
    target_pkg="$(device shell dumpsys window | grep -m1 'mCurrentFocus=' | tr -d '\r' | sed -n 's/.* \([A-Za-z0-9_.]*\)\/.*/\1/p' | head -1)"
fi
[[ -n "$target_pkg" ]] || { echo "请指定要诊断的应用包名。用法: $0 $target_avd com.example.app"; exit 1; }
appuid="$(device shell pm list packages -U "$target_pkg" | tr -d '\r' | awk -v p="package:$target_pkg" '$1==p && $2~/^uid:[0-9]+$/ {sub(/^uid:/,"",$2);print $2;exit}')"
[[ "$appuid" =~ ^[0-9]+$ ]] || { echo "未在 $target_avd 中找到应用 $target_pkg。"; exit 1; }
mkdir -p .diagnostics
out="$(mktemp ".diagnostics/${target_avd}.XXXXXX")"
tmp="$(mktemp -d)"
app_stream='' system=''
stop_capture() {
    for p in "$app_stream" "$system"; do
        if [[ -n "$p" ]]; then kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; fi
    done
    app_stream=''; system=''
}
trap 'stop_capture; rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM
filter() {
  LC_ALL=C awk '
  {
    body=$0
    sub(/^[^(]*\([ ]*[0-9]+\):[ ]*/, "", body)
    msg=tolower(body)
    if (msg ~ /hook mmap|isnamepayloaddex|https?:|token|password|cookie|authorization|session|account|phone|openid|login|uid=|email|@|bearer|signature|secret/) next
    if (msg !~ /shader|colorbuffer|egl_|gl_(invalid|out_of_memory|error)|gltex|gldraw|glcompile|gllink|compressedtex|texture|astc|etc2|framebuffer|gles|opengl|vulkan|vk_error|gralloc|out of memory|alloc(ation)? failed|failed to (open|load|decode)|resource error|asset.*(fail|error)|enospc|eacces|unsatisfiedlinkerror|glsl|decompress|unsupported format|render target|gpu fault|eglcontext|bad_alloc|png error|crc error|decode failed|lmkd|low memory/) next
    key=substr(msg,1,300)
    gsub(/0x[0-9a-f]+/, "ADDR", key)
    gsub(/[0-9]+/, "N", key)
    if (!seen[key]++ && ++n<=240) { print substr($0,1,360); fflush() }
  }'
}
mkfifo "$tmp/app" "$tmp/gfx"
filter < "$tmp/app" > "$tmp/app.txt" & reader1=$!
filter < "$tmp/gfx" > "$tmp/gfx.txt" & reader2=$!
"$adb" -s "$serial" logcat -v time --uid="$appuid" -T 12000 > "$tmp/app" & app_stream=$!
"$adb" -s "$serial" logcat -v time -T 5000 -s EGL_emulation gfxstream gralloc4 libEGL OpenGLRenderer ANGLE Vulkan SurfaceFlinger lmkd > "$tmp/gfx" & system=$!
sleep 1
if ! kill -0 "$app_stream" 2>/dev/null || ! kill -0 "$system" 2>/dev/null; then
    echo "日志流未启动，请检查上面的 adb 报错。"; exit 1
fi
echo "正在记录 $target_avd ($target_pkg)。请重开目标应用复现画面异常并等待 10 秒，随后按回车结束。"
read -r
stop_capture
wait "$reader1"; wait "$reader2"
check_device
{
  echo '=== 应用启动与图形日志 ==='
  if [[ -s "$tmp/app.txt" ]]; then cat "$tmp/app.txt"; else echo '没有匹配的应用图形或资源信息'; fi
  echo '=== 图形服务 ==='
  cat "$tmp/gfx.txt"
  device shell dumpsys SurfaceFlinger | grep -Ei 'GLES:|GL_RENDERER' | head -3
  echo '=== 虚拟机环境 ==='
  grep -E '^hw\.(gpu.mode|ramSize) *=' "$HOME/.android/avd/${target_avd}.avd/hardware-qemu.ini" 2>/dev/null || true
  device shell df -h /data
  device shell cat /proc/meminfo | grep -E '^(MemTotal|MemAvailable|SwapFree):' || true
  device shell dumpsys meminfo "$target_pkg" | grep -E 'TOTAL PSS:|Graphics:|Native Heap:|GL mtrack|EGL mtrack' | head -12
} > "$out"
echo "已保存到 $PWD/$out"
