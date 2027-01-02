#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/swift.sh build -c release -debug-info-format none
./Scripts/build-toolbar.sh "$PWD/.build/ToolbarPlugins"
app="$PWD/dist/青屿.app"
if [[ "${1:-}" == "--preview" ]]; then app="$PWD/dist/青屿-开发版.app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Island "$app/Contents/MacOS/Island.new"
mv -f "$app/Contents/MacOS/Island.new" "$app/Contents/MacOS/Island"
xcrun clang -Os -Wall -Wextra -Werror -mmacosx-version-min=14.0 Scripts/PlayerLauncher.c -o .build/PlayerLauncher
codesign --force --sign - .build/PlayerLauncher
cp .build/PlayerLauncher "$app/Contents/MacOS/PlayerLauncher"
mkdir -p "$app/Contents/PlugIns/generic"
cp .build/ToolbarPlugins/generic/libIslandToolbar.dylib "$app/Contents/PlugIns/generic/"
xcrun clang -Os -Wall -Wextra -Werror -mmacosx-version-min=14.0 Scripts/ShortcutLauncher.c -o .build/ShortcutLauncher
codesign --force --sign - .build/ShortcutLauncher
cp .build/ShortcutLauncher "$app/Contents/MacOS/ShortcutLauncher"
icons="$PWD/.build/IconAssets"
CLANG_MODULE_CACHE_PATH="$PWD/.build/modules" swift Scripts/Icons.swift "$icons"
for name in Island Player; do
    if ! cmp -s "$icons/$name.icns" "$app/Contents/Resources/$name.icns"; then
        cp "$icons/$name.icns" "$app/Contents/Resources/"
    fi
done
cp Scripts/Setup.command "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>青屿</string>
<key>CFBundleIdentifier</key><string>local.island.Android</string>
<key>CFBundleExecutable</key><string>Island</string>
<key>CFBundleIconFile</key><string>Island.icns</string>
<key>CFBundleVersion</key><string>36</string>
<key>CFBundleShortVersionString</key><string>0.5.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleURLTypes</key>
<array>
<dict>
<key>CFBundleURLName</key><string>local.island.Android.shortcut</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>CFBundleURLSchemes</key>
<array><string>island</string></array>
</dict>
</array>
</dict></plist>
PLIST
if [[ "${1:-}" == "--preview" ]]; then
    plutil -replace CFBundleName -string "青屿-开发版" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string 43 "$app/Contents/Info.plist"
fi
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
# Finder watches the bundle directory, not just the files in Contents.
touch "$app"
echo "$app"
