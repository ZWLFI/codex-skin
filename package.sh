#!/bin/zsh
set -euo pipefail
project_dir=${0:A:h}
"$project_dir/build.sh"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$project_dir/Info.plist")
cd "$project_dir/dist"
archive="Codex-Skin-$version-universal.zip"
/usr/bin/codesign --verify --deep --strict 'Codex Skin.app'
/usr/bin/codesign --verify --deep --strict 'GPT 皮肤版.app'
staging=$(mktemp -d "$project_dir/dist/release.XXXXXX")
trap 'rm -rf "$staging"' EXIT
for bundle in 'Codex Skin.app' 'GPT 皮肤版.app'; do
  /usr/bin/ditto --norsrc "$bundle" "$staging/$bundle"
done
/usr/bin/ditto -c -k --norsrc "$staging" "$archive"
/usr/bin/shasum -a 256 "$archive" > "$archive.sha256"
printf 'Release package: %s/dist/%s\n' "$project_dir" "$archive"
