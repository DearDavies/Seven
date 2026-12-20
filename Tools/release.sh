#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
source "$project_dir/Tools/signing.sh"

fail() {
  print -u2 -- "$1"
  exit 1
}

make_dmg=false
transition=false
usage="用法：./Tools/release.sh [--transition] [--dmg]"
while (( $# > 0 )); do
  case "$1" in
    --dmg) make_dmg=true ;;
    --transition) transition=true ;;
    -h|--help)
      print "$usage"
      print "默认构建 Apple 芯片（arm64）与 Intel（x86_64）分架构发布包并更新各自更新源。"
      print "使用 --transition 构建供旧通用版迁移的 Universal 过渡包并更新 appcast.xml。"
      print "需要可用的 Developer ID Application 证书、SEVEN_NOTARY_PROFILE 与 Sparkle 签名密钥。"
      exit 0
      ;;
    *) fail "$usage" ;;
  esac
  shift
done

cd "$project_dir"
mkdir -p "$project_dir/.build"
zmodload zsh/system
release_lock="$project_dir/.build/seven-release.lock"
: >> "$release_lock"
zsystem flock -t 0 "$release_lock" || fail "已有发布任务在此 worktree 运行。"

identity_record="$(find_signing_identity "${SEVEN_SIGN_IDENTITY:-}" true)"
[[ -n "$identity_record" ]] || fail "缺少可用的 Developer ID Application 签名身份。请安装证书与私钥，或检查 SEVEN_SIGN_IDENTITY。"
IFS=$'\t' read -r signing_identity _ <<< "$identity_record"
[[ -n "${SEVEN_NOTARY_PROFILE:-}" ]] || fail "缺少 SEVEN_NOTARY_PROFILE。请先运行 xcrun notarytool store-credentials 并设置钥匙串配置名。"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)"
minimum_system="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Info.plist)"
public_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' Info.plist 2>/dev/null)" ||
  fail "Info.plist 缺少 SUPublicEDKey。请填入 Sparkle 的公开签名密钥。"
[[ "$public_key" =~ '^[A-Za-z0-9+/]{43}=$' ]] ||
  fail "请将 Sparkle generate_keys 输出的公钥填入 Info.plist 的 SUPublicEDKey。"
[[ "$version" =~ '^[0-9]+(\.[0-9]+){1,2}$' && "$build" =~ '^[0-9]+$' ]] ||
  fail "请在 Info.plist 中设置数字版本号及递增的整数构建号。"
destination="$project_dir/dist/v$version"
[[ ! -e "$destination" ]] || fail "dist/v$version 已存在。请先移出已有产物，再重试发布。"

for required_feed in appcast.xml appcast-arm64.xml appcast-x86_64.xml; do
  [[ -f "$project_dir/$required_feed" ]] || fail "缺少更新源文件 $required_feed。"
done

# Build 86 (0.20.6) was the last legacy universal release without arch-feed routing;
# split releases require a universal transition build (>= 87) in appcast.xml first.
min_transition_build=87

if [[ "$transition" == true ]]; then
  /usr/bin/python3 "$project_dir/Tools/release_appcast.py" --preflight \
    --arch universal --feed "$project_dir/appcast.xml" \
    --forbid-populated-feed "$project_dir/appcast-arm64.xml" \
    --forbid-populated-feed "$project_dir/appcast-x86_64.xml" \
    --version "$version" --build "$build"
else
  for arch in arm64 x86_64; do
    /usr/bin/python3 "$project_dir/Tools/release_appcast.py" --preflight \
      --arch "$arch" --feed "$project_dir/appcast-$arch.xml" \
      --reference-feed "$project_dir/appcast.xml" \
      --min-reference-build "$min_transition_build" \
      --version "$version" --build "$build"
  done
fi

swift package resolve
sparkle_tools="$project_dir/.build/artifacts/sparkle/Sparkle/bin"
[[ -x "$sparkle_tools/BinaryDelta" && -x "$sparkle_tools/sign_update" && -x "$sparkle_tools/generate_keys" ]] ||
  fail "SwiftPM 的 Sparkle 工具未找到，请检查依赖下载。"
key_account="${SEVEN_SPARKLE_KEY_ACCOUNT:-seven}"
if ! keychain_public_key="$("$sparkle_tools/generate_keys" --account "$key_account" -p)"; then
  fail "钥匙串缺少 Sparkle 签名密钥。请先运行 generate_keys --account seven，或设置 SEVEN_SPARKLE_KEY_ACCOUNT 使用已有密钥。"
fi
[[ "$keychain_public_key" == "$public_key" ]] ||
  fail "Sparkle 钥匙串密钥与 Info.plist 的 SUPublicEDKey 不匹配。"

stage_dir="$(mktemp -d "$project_dir/.build/seven-release.XXXXXX")"
trap 'rm -rf "$stage_dir"' EXIT
mkdir -p "$stage_dir/output" "$stage_dir/symbols"

notarize() {
  local archive="$1"
  local result="$stage_dir/notary.plist"
  local submission_status submission_id
  if ! xcrun notarytool submit "$archive" --wait --keychain-profile "$SEVEN_NOTARY_PROFILE" \
       --output-format plist > "$result"; then
    fail "公证提交失败。请检查 SEVEN_NOTARY_PROFILE、Apple 返回的错误及网络连接。"
  fi
  submission_status="$(plutil -extract status raw -o - "$result")"
  submission_id="$(plutil -extract id raw -o - "$result")"
  [[ "$submission_status" == Accepted ]] ||
    fail "Apple 公证状态为 $submission_status。请使用 xcrun notarytool log $submission_id 查看详情。"
}

package_arch() {
  local arch="$1"
  local suffix=""
  local -a build_flags
  local expected_feed_suffix="/appcast.xml"
  if [[ "$arch" == universal ]]; then
    build_flags=(--universal)
  else
    suffix="-$arch"
    build_flags=(--arch "$arch")
    expected_feed_suffix="/appcast-$arch.xml"
  fi

  local work_dir="$stage_dir/work/$arch"
  local app="$work_dir/Seven.app"
  local zip="$stage_dir/output/Seven-$version$suffix.zip"
  mkdir -p "$work_dir"

  # Sparkle requires 0755 on its executable for both creating and selecting deltas.
  # Limit the packaging umask to the build in our private staging directory.
  (
    umask 022
    SEVEN_BUILD_OUTPUT_DIR="$work_dir" SEVEN_DSYM_OUTPUT_DIR="$work_dir/dsym" \
      SEVEN_SIGN_IDENTITY="$signing_identity" ./build-app.sh release "${build_flags[@]}"
  )
  [[ "$(stat -Lf '%Lp' "$app/Contents/Frameworks/Sparkle.framework/Sparkle")" == 755 ]] ||
    fail "Sparkle 可执行文件权限必须为 0755，请检查构建目录中的框架副本。"
  local actual_feed
  actual_feed="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Info.plist")"
  [[ "$actual_feed" == *"$expected_feed_suffix" ]] ||
    fail "构建产物 SUFeedURL ($actual_feed) 与目标架构 $arch 不符。"

  local dsym_bundle="$work_dir/dsym/Seven.dSYM"
  [[ -d "$dsym_bundle" ]] || fail "未生成 $arch 的 Seven.dSYM 符号表。"
  local dwarf_dump="$work_dir/dsym-info.txt"
  xcrun dwarfdump --debug-info "$dsym_bundle" > "$dwarf_dump" || fail "无法读取 Seven.dSYM 的 DWARF 调试信息。"
  if grep -qE 'DW_AT_comp_dir.*"/Users/' "$dwarf_dump"; then
    fail "Seven.dSYM ($arch) 的 DWARF 仍包含本机 /Users/ 路径，已中止归档。"
  fi
  rm -f "$dwarf_dump"
  ditto -c -k --keepParent "$dsym_bundle" "$stage_dir/symbols/Seven-$version$suffix.dSYM.zip"

  # Apple accepts ZIPs for notarization, but the ticket is stapled to the app bundle; repackage the final ZIP from the stapled app.
  ditto -c -k --keepParent "$app" "$work_dir/notarization.zip"
  notarize "$work_dir/notarization.zip"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  ditto -c -k --zlibCompressionLevel 9 --keepParent "$app" "$zip"

  if [[ "$make_dmg" == true ]]; then
    local dmg="$stage_dir/output/Seven-$version$suffix.dmg"
    ./Tools/build-dmg.sh "$app" "$dmg"
    codesign --sign "$signing_identity" --timestamp "$dmg"
    notarize "$dmg"
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
  fi
}

mkdir -p "$project_dir/dist/symbols"
if [[ "$transition" == true ]]; then
  package_arch universal
  /usr/bin/python3 "$project_dir/Tools/release_appcast.py" \
    --arch universal --feed "$project_dir/appcast.xml" \
    --forbid-populated-feed "$project_dir/appcast-arm64.xml" \
    --forbid-populated-feed "$project_dir/appcast-x86_64.xml" \
    --version "$version" --build "$build" --minimum-system "$minimum_system" \
    --archive "$stage_dir/output/Seven-$version.zip" \
    --output "$stage_dir/appcast.xml" \
    --history "$project_dir/dist" \
    --tools "$sparkle_tools" --account "$key_account"

  mv "$stage_dir/output" "$destination"
  mv "$stage_dir/symbols/Seven-$version.dSYM.zip" "$project_dir/dist/symbols/Seven-$version.dSYM.zip"
  mv "$stage_dir/appcast.xml" "$project_dir/appcast.xml"
  print "通用过渡版产物已生成。请上传以下全部产物到 GitHub Release v$version，确认可下载后再提交 appcast.xml："
  printf '  %s\n' "$destination"/*(N.)
  print "私有符号表已归档于 dist/symbols/Seven-$version.dSYM.zip（请勿上传到公开 Release）。"
else
  for arch in arm64 x86_64; do
    package_arch "$arch"
    /usr/bin/python3 "$project_dir/Tools/release_appcast.py" \
      --arch "$arch" --feed "$project_dir/appcast-$arch.xml" \
      --reference-feed "$project_dir/appcast.xml" \
      --min-reference-build "$min_transition_build" \
      --version "$version" --build "$build" --minimum-system "$minimum_system" \
      --archive "$stage_dir/output/Seven-$version-$arch.zip" \
      --output "$stage_dir/appcast-$arch.xml" \
      --history "$project_dir/dist" \
      --tools "$sparkle_tools" --account "$key_account"
  done

  mv "$stage_dir/output" "$destination"
  mv "$stage_dir/symbols/Seven-$version-arm64.dSYM.zip" "$project_dir/dist/symbols/Seven-$version-arm64.dSYM.zip"
  mv "$stage_dir/symbols/Seven-$version-x86_64.dSYM.zip" "$project_dir/dist/symbols/Seven-$version-x86_64.dSYM.zip"
  mv "$stage_dir/appcast-arm64.xml" "$project_dir/appcast-arm64.xml"
  mv "$stage_dir/appcast-x86_64.xml" "$project_dir/appcast-x86_64.xml"
  print "分架构发布产物已生成。请上传以下全部产物到 GitHub Release v$version，确认可下载后再提交 appcast-arm64.xml 与 appcast-x86_64.xml："
  printf '  %s\n' "$destination"/*(N.)
  print "私有符号表已归档于 dist/symbols/Seven-$version-arm64.dSYM.zip 与 dist/symbols/Seven-$version-x86_64.dSYM.zip（请勿上传到公开 Release）。"
fi
