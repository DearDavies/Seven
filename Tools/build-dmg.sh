#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"

fail() {
  print -u2 -- "$1"
  exit 1
}

[[ $# == 2 ]] || fail "用法：./Tools/build-dmg.sh <Seven.app> <输出.dmg>"
app="$1"
output="$2"
app="${app:A}"
output="${output:A}"
background="$project_dir/Resources/DMG/background.png"
volume_icon="$app/Contents/Resources/AppIcon.icns"
[[ -d "$app" && -s "$volume_icon" ]] || fail "应用包不存在或缺少 AppIcon.icns。"
[[ -s "$background" ]] || fail "缺少 DMG 背景图。"
[[ "$output" == *.dmg && ! -d "$output" ]] || fail "输出必须是 .dmg 文件路径。"
mkdir -p "${output:h}"

# Separate from the release staging directory so caller cleanup never touches a still-mounted volume.
stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/seven-dmg.XXXXXX")"
volume="$stage_dir/mount"
image="$stage_dir/Seven-rw.dmg"

is_mounted() {
  [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$stage_dir")" ]]
}

cleanup() {
  if is_mounted && ! hdiutil detach "$volume" -quiet; then
    # Force-detach only the mount point dedicated to this build; if that still fails, keep the staging directory for recovery.
    if ! hdiutil detach "$volume" -force -quiet; then
      print -u2 "无法卸载临时镜像，请检查 $volume。"
      return 1
    fi
  fi
  rm -rf "$stage_dir"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir "$volume"
app_kib="$(du -sk "$app" | awk '{print $1}')"
# Capacity-sized UDIF images default to writable UDRW, leaving room for Finder layout and filesystem metadata.
hdiutil create -type UDIF -size "$((app_kib + 16384))k" -fs HFS+ -volname Seven "$image"
hdiutil attach "$image" -mountpoint "$volume" -nobrowse -noautoopen

ditto "$app" "$volume/Seven.app"
ln -s /Applications "$volume/Applications"
mkdir "$volume/.background"
cp "$background" "$volume/.background/background.png"
cp "$volume_icon" "$volume/.VolumeIcon.icns"
xcrun SetFile -a C "$volume"

/usr/bin/osascript "$project_dir/Tools/layout-dmg.applescript" "$volume"
for attempt in {1..20}; do
  [[ -s "$volume/.DS_Store" ]] && break
  sleep 0.25
done
[[ -s "$volume/.DS_Store" ]] || fail "Finder 未保存 DMG 窗口布局。"
sync
hdiutil detach "$volume"
hdiutil convert "$image" -format ULMO -o "$stage_dir/Seven.dmg"
mv -f "$stage_dir/Seven.dmg" "$output"
print -r -- "$output"
