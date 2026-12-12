#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h}
app="$project_dir/dist/Codex Skin.app"
shortcut="$project_dir/dist/GPT 皮肤版.app"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$shortcut/Contents/MacOS" "$shortcut/Contents/Resources"
for arch in arm64 x86_64; do
  /usr/bin/swiftc -parse-as-library -swift-version 5 -O \
    -target "$arch-apple-macos13.0" \
    -framework AppKit -framework UniformTypeIdentifiers -framework SwiftUI \
    "$project_dir/SkinConnection.swift" "$project_dir/CodexBackground.swift" "$project_dir/SkinPreferences.swift" \
    -o "$project_dir/dist/CodexBackground-$arch"
  /usr/bin/swiftc -swift-version 5 -O -target "$arch-apple-macos13.0" \
    "$project_dir/SkinShortcut.swift" -o "$project_dir/dist/SkinShortcut-$arch"
done
/usr/bin/lipo -create "$project_dir/dist/CodexBackground-arm64" \
  "$project_dir/dist/CodexBackground-x86_64" -output "$app/Contents/MacOS/CodexBackground"
cp "$project_dir/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/lipo -create "$project_dir/dist/SkinShortcut-arm64" "$project_dir/dist/SkinShortcut-x86_64" \
  -output "$shortcut/Contents/MacOS/SkinShortcut"
plist="$shortcut/Contents/Info.plist"
cp "$project_dir/Info.plist" "$plist"
plutil -replace CFBundleName -string 'GPT 皮肤版' "$plist"
plutil -replace CFBundleDisplayName -string 'GPT 皮肤版' "$plist"
plutil -replace CFBundleIdentifier -string 'com.local.codex-skin.shortcut' "$plist"
plutil -replace CFBundleExecutable -string SkinShortcut "$plist"
printf 'open-gpt\n' > "$shortcut/Contents/Resources/OpenGPT.codexskin"
/usr/bin/swift "$project_dir/generate-icon.swift" --shortcut
/usr/bin/codesign --force --sign - "$shortcut"
"$app/Contents/MacOS/CodexBackground" --self-test
printf '已生成：%s\n' "$app"
