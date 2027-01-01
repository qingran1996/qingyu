#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/.build/toolbar-qt"
qt="${ISLAND_QT_ROOT:-$cache/6.5.3/macos}"
lib="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}/emulator/lib64/qt/lib"
mkdir -p "$cache" "$1/generic"
if [[ -n "${ISLAND_QT_ROOT:-}" && ! -x "$qt/libexec/moc" ]]; then
    echo "ISLAND_QT_ROOT 应指向 Qt 6.5.3 macOS 目录，缺少 libexec/moc" >&2
    exit 1
fi
if [[ ! -x "$qt/libexec/moc" ]]; then
    # Only the build needs Qt's headers and moc. The player supplies the runtime.
    path="online/qtsdkrepository/mac_x64/desktop/qt6_653/qt.qt6.653.clang_64/6.5.3-0-202309260341qtbase-MacOS-MacOS_12-Clang-MacOS-MacOS_12-X86_64-ARM64.7z"
    curl -fLsS --max-time 120 "https://download.qt.io/$path" -o "$cache/qtbase.7z" ||
        curl -fLsS --max-time 120 "https://mirrors.tuna.tsinghua.edu.cn/qt/$path" -o "$cache/qtbase.7z"
    echo "d861a82acfc2015e7fb48c20087a1066e7af31932dd99ba272169b3ae4c8b386  $cache/qtbase.7z" | shasum -a 256 -c -
    bsdtar -xf "$cache/qtbase.7z" -C "$cache"
fi
"$qt/libexec/moc" -F "$qt/lib" Scripts/Toolbar.cpp -o "$cache/Toolbar.moc"
output="$1/generic/libIslandToolbar.dylib"
xcrun clang++ -std=c++17 -Os -fvisibility=hidden -mmacosx-version-min=14.0 -dynamiclib \
    -iframework "$qt/lib" -I "$cache" Scripts/Toolbar.cpp Scripts/WindowControls.mm -framework AppKit "$lib"/libQt6{Core,Gui,Widgets}AndroidEmu.6.5.3.dylib \
    -Wl,-install_name,@rpath/libIslandToolbar.dylib -o "$output"
codesign --force --sign - "$output"
