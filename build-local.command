#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
out=$(mktemp -d "${TMPDIR:-/tmp}/tnm.XXXXXX")
app="$out/TypingNoiseMonitor.app"
c="$app/Contents"
mkdir -p "$c/MacOS" "$c/Resources" "$out/AppIcon.iconset"
cp -R TypingQuiet "$out/TypingQuiet"
sed -i "" "s/@State /@LocalViewState /g" "$out/TypingQuiet/Views/SettingsView.swift"
echo "import SwiftUI" > "$out/TypingQuiet/LocalViewState.swift"
echo "typealias LocalViewState<Value> = SwiftUI.State<Value>" >> "$out/TypingQuiet/LocalViewState.swift"
swiftc -module-cache-path "${TNM_CACHE:-$out/cache}" -swift-version 5 -target arm64-apple-macosx13.0 -O -whole-module-optimization -module-name TypingNoiseMonitor "$out"/TypingQuiet/**/*.swift -o "$c/MacOS/TypingNoiseMonitor"
p="$c/Info.plist"
cp TypingQuiet/Info.plist "$p"
plutil -replace CFBundleExecutable -string TypingNoiseMonitor "$p"
plutil -replace CFBundleName -string TypingNoiseMonitor "$p"
plutil -replace CFBundleIdentifier -string org.typingnoisemonitor.TypingQuiet.local "$p"
plutil -replace CFBundleShortVersionString -string 2.2.3 "$p"
plutil -replace CFBundleVersion -string 69 "$p"
plutil -replace LSMinimumSystemVersion -string 13.0 "$p"
plutil -insert CFBundleIconFile -string AppIcon "$p"
for size in 16 32 128 256 512; do
  for scale in '' '@2x'; do
    cp "TypingQuiet/Assets.xcassets/AppIcon.appiconset/AppIcon-$size$scale.png" "$out/AppIcon.iconset/icon_${size}x${size}${scale}.png"
  done
done
iconutil -c icns "$out/AppIcon.iconset" -o "$c/Resources/AppIcon.icns"
cp TypingQuiet/Assets.xcassets/LoudTypingAlert.imageset/loud-typing-alert.png "$c/Resources/LoudTypingAlert.png"
codesign --sign - --options runtime --entitlements TypingQuiet/TypingQuiet.entitlements "$app"
codesign --verify --strict --verbose "$app"
echo "$app"
dest="$HOME/Applications/TypingNoiseMonitor.app"
if [[ -e /Applications/TypingNoiseMonitor.app ]]; then
  dest=/Applications/TypingNoiseMonitor.app
fi
if [[ -e "$dest" ]]; then
  echo "既存版を残しました。終了してから上記のアプリと入れ替えてください。"
else
  mkdir -p "$HOME/Applications"
  mv -n "$app" "$dest"
  echo "インストール先: $dest"
fi
