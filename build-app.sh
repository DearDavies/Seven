#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h}"
source "$project_dir/Tools/signing.sh"

configuration="release"
variant=""
target_arch=""
universal=false
local_signing=false
compile_only=false
usage() {
  print -u2 "用法：./build-app.sh [release|debug] [--variant <name>] [--arch arm64|x86_64 | --universal] [--local-signing]\n      ./build-app.sh --compile-only"
  exit 2
}
if (( $# > 0 )) && [[ "$1" == release || "$1" == debug ]]; then
  configuration="$1"
  shift
fi
while (( $# > 0 )); do
  case "$1" in
    --variant)
      (( $# >= 2 )) || usage
      [[ -z "$variant" && "$2" =~ '^[a-z0-9-]+$' ]] || usage
      variant="$2"
      shift
      ;;
    --arch)
      (( $# >= 2 )) || usage
      [[ -z "$target_arch" && ( "$2" == arm64 || "$2" == x86_64 ) ]] || usage
      target_arch="$2"
      shift
      ;;
    --universal) universal=true ;;
    --local-signing) local_signing=true ;;
    --compile-only) compile_only=true ;;
    *) usage ;;
  esac
  shift
done
if [[ "$universal" == true && -n "$target_arch" ]]; then
  usage
fi
if [[ "$compile_only" == true && ( "$configuration" != release || -n "$variant$target_arch" || "$universal" == true || "$local_signing" == true ) ]]; then
  usage
fi

cd "$project_dir"
mkdir -p "$project_dir/.build"
zmodload zsh/system
build_lock="$project_dir/.build/seven-build.lock"
: >> "$build_lock"
if ! zsystem flock -t 0 "$build_lock"; then
  print -u2 "已有打包任务在此 worktree 运行。"
  exit 1
fi

build_arguments=(-c "$configuration")
if [[ -n "$variant" ]]; then
  build_arguments+=(-Xswiftc -DSEVEN_DEVELOPMENT)
fi
if [[ "$configuration" == release ]]; then
  # The app has no public library API. Keep statically linked Markdown symbols private.
  build_arguments+=(
    -Xswiftc -Osize
    -Xswiftc -cross-module-optimization
    # Emit one LLVM module instead of one per source file, so -Osize outlines repeated instructions across files.
    # Mostly shrinks arm64. This is a hidden frontend flag: if a toolchain update breaks it, remove the next line.
    -Xswiftc -Xfrontend -Xswiftc -enable-single-module-llvm-emission
    -Xlinker -exported_symbol -Xlinker _main
    -Xswiftc -debug-prefix-map -Xswiftc "$project_dir=/seven"
    -Xcc "-fdebug-prefix-map=$project_dir=/seven"
  )
fi

# Compile the native slice with the exact release flags and no signing, so CI notices when a toolchain breaks or ignores them.
if [[ "$compile_only" == true ]]; then
  swift build "${build_arguments[@]}"
  objects=("$(swift build "${build_arguments[@]}" --show-bin-path)"/Seven.build/*.o(N))
  with_code="$(xcrun size -m "${objects[@]}" | awk '/__text\)?:/ && $NF > 0 { count++ } END { print count + 0 }')"
  # With one LLVM module nearly all code lands in one object file; otherwise every source file has its own.
  if (( ${#objects} == 0 || with_code == 0 || with_code * 4 > ${#objects} )); then
    print -u2 "单 LLVM 模块输出未生效：${#objects} 个目标文件中有 $with_code 个包含代码。请检查 -enable-single-module-llvm-emission。"
    exit 1
  fi
  print "Release 编译通过，${#objects} 个目标文件中有 $with_code 个包含代码。"
  exit 0
fi

output_dir="${SEVEN_BUILD_OUTPUT_DIR:-$project_dir}"
if [[ ! -d "$output_dir" ]]; then
  print -u2 "打包输出目录不存在。"
  exit 1
fi
output_dir="${output_dir:A}"
app_name="Seven"
bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Info.plist)"
if [[ -n "$variant" ]]; then
  app_name+="-$variant"
  bundle_identifier+=".$variant"
fi
# Exit early if signing credentials are missing, preserving the existing trial bundle.
signing_arguments=(--force)
identity_record=""
release_signing=false
if [[ -n "${SEVEN_SIGN_IDENTITY:-}" ]]; then
  identity_record="$(find_signing_identity "$SEVEN_SIGN_IDENTITY")"
  if [[ -z "$identity_record" ]]; then
    print -u2 "未找到 SEVEN_SIGN_IDENTITY 指定的可用签名身份。请检查证书及其私钥。"
    exit 1
  fi
elif [[ "$local_signing" == false ]]; then
  identity_record="$(find_signing_identity "" true)"
fi

if [[ -n "$identity_record" ]]; then
  IFS=$'\t' read -r signing_identity identity_name <<< "$identity_record"
  [[ "$identity_name" != "Developer ID Application:"* ]] || release_signing=true
  case "$identity_name" in
    "Developer ID Application:"*|"Apple Development:"*|"Apple Distribution:"*|"Mac Developer:"*|"3rd Party Mac Developer Application:"*)
      signing_arguments+=(--options runtime --timestamp)
      ;;
    *) signing_arguments+=(--timestamp=none) ;;
  esac
else
  signing_dir="$HOME/Library/Application Support/Seven/BuildSigning"
  signing_keychain="$signing_dir/SevenBuild.keychain-db"
  signing_password_file="$signing_dir/keychain-password"
  if [[ ! -f "$signing_keychain" || ! -f "$signing_password_file" ]]; then
    print -u2 "本机开发签名尚未配置。请先运行 ./setup-local-signing.sh。"
    exit 1
  fi
  security unlock-keychain -p "$(<"$signing_password_file")" "$signing_keychain"
  signing_identity="$(security find-identity -v -p codesigning "$signing_keychain" | awk '/"Seven Local Development"/ && !found++ { print $2 }')"
  if [[ -z "$signing_identity" ]]; then
    print -u2 "Seven Local Development 签名身份不可用。请重新运行 ./setup-local-signing.sh。"
    exit 1
  fi
  signing_arguments+=(--keychain "$signing_keychain" --timestamp=none)
fi
signing_arguments+=(--sign "$signing_identity")

tmp_dir="$(mktemp -d "$project_dir/.build/seven-app.XXXXXX")"
app="$tmp_dir/$app_name.app"
output_app="$output_dir/$app_name.app"
cleanup_build() {
  if [[ -e "$tmp_dir/previous.app" || -L "$tmp_dir/previous.app" ]] &&
     [[ ! -e "$output_app" && ! -L "$output_app" ]]; then
    if ! mv "$tmp_dir/previous.app" "$output_app"; then
      print -u2 "无法恢复上一个包，已保留在 $tmp_dir/previous.app。"
      return
    fi
  fi
  rm -rf "$tmp_dir"
}
trap cleanup_build EXIT

build_slice() {
  local output_binary="$1"
  shift
  swift build "${build_arguments[@]}" "$@"
  binary_dir="$(swift build "${build_arguments[@]}" "$@" --show-bin-path)"
  cp "$binary_dir/Seven" "$output_binary"
  # SwiftPM appends local toolchain rpaths to CLI binaries; distributable bundles should link only system and bundled libraries.
  local extra_rpaths
  extra_rpaths="$(xcrun otool -l "$output_binary" | awk '
    $2 == "LC_RPATH" {
      getline; getline
      sub(/^[[:space:]]*path /, ""); sub(/ \(offset [[:digit:]]+\)$/, "")
      if ($0 ~ /^\// && $0 != "/usr/lib/swift") print
    }
  ')"
  if [[ -n "$extra_rpaths" ]]; then
    codesign --remove-signature "$output_binary"
    local rpath
    for rpath in "${(@f)extra_rpaths}"; do
      xcrun install_name_tool -delete_rpath "$rpath" "$output_binary"
    done
  fi
}

if [[ "$universal" == true ]]; then
  build_slice "$tmp_dir/Seven-arm64" --arch arm64
  build_slice "$tmp_dir/Seven-x86_64" --arch x86_64
  xcrun lipo -create "$tmp_dir/Seven-arm64" "$tmp_dir/Seven-x86_64" -output "$tmp_dir/Seven"
  xcrun lipo "$tmp_dir/Seven" -verify_arch arm64 x86_64
elif [[ -n "$target_arch" ]]; then
  build_slice "$tmp_dir/Seven" --arch "$target_arch"
  xcrun lipo "$tmp_dir/Seven" -verify_arch "$target_arch"
  if [[ "$(xcrun lipo -archs "$tmp_dir/Seven")" != "$target_arch" ]]; then
    print -u2 "构建产物架构与 --arch $target_arch 不符。"
    exit 1
  fi
else
  build_slice "$tmp_dir/Seven"
fi
if [[ -n "${SEVEN_DSYM_OUTPUT_DIR:-}" ]]; then
  mkdir -p "$SEVEN_DSYM_OUTPUT_DIR"
  dsym_output="$SEVEN_DSYM_OUTPUT_DIR/$app_name.dSYM"
  rm -rf "$dsym_output"
  if [[ "$configuration" == release ]]; then
    xcrun dsymutil --object-prefix-map "/seven=$project_dir" "$tmp_dir/Seven" -o "$dsym_output"
  else
    xcrun dsymutil "$tmp_dir/Seven" -o "$dsym_output"
  fi
fi
if [[ "$configuration" == release ]]; then
  codesign --remove-signature "$tmp_dir/Seven" 2>/dev/null || true
  xcrun strip "$tmp_dir/Seven"
fi
sparkle_source="$binary_dir/Sparkle.framework"
if [[ ! -f "$sparkle_source/Versions/Current/Sparkle" ]]; then
  print -u2 "SwiftPM 构建目录中缺少 Sparkle.framework。"
  exit 1
fi

# Keep the app icon in a standalone ICNS so the catalog contains only in-app assets.
compiled_assets="$tmp_dir/compiled"
mkdir -p "$compiled_assets"
xcrun actool "$project_dir/Resources/Assets.xcassets" \
  "$project_dir/Resources/Symbols.xcassets" --compile "$compiled_assets" \
  --platform macosx --minimum-deployment-target 14.0 --optimization space \
  --product-type com.apple.product-type.application \
  --output-partial-info-plist "$tmp_dir/assets.plist" --errors --warnings \
  --output-format human-readable-text
if [[ ! -s "$compiled_assets/Assets.car" || ! -s "$project_dir/Resources/AppIcon.icns" ]]; then
  print -u2 "打包缺少 Assets.car 或 Resources/AppIcon.icns。"
  exit 1
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/BrandIcons" "$app/Contents/Frameworks"
cp "$tmp_dir/Seven" "$app/Contents/MacOS/Seven"
framework="$app/Contents/Frameworks/Sparkle.framework"
# Match the framework and its nested helpers to the app before re-signing.
if [[ "$universal" == true ]]; then
  cp -RP "$sparkle_source" "$framework"
else
  app_arch="$(xcrun lipo -archs "$tmp_dir/Seven")"
  ditto --arch "$app_arch" "$sparkle_source" "$framework"
fi
# Keep the build-time headers, module maps, unused sandbox XPC services, and unsupported localizations out of the embedded copy.
# Non-sandboxed Seven does not enable SUEnableInstallerLauncherService or SUEnableDownloaderService; restore XPCServices if App Sandbox is ever enabled.
sparkle_version="$framework/Versions/Current"
chmod 755 "$sparkle_version/Sparkle"
for item in Headers PrivateHeaders Modules; do
  rm -rf "$framework/$item" "$sparkle_version/$item"
done
rm -rf "$sparkle_version/XPCServices"
for sparkle_lproj in \
  "$sparkle_version"/Resources/*.lproj(N/) \
  "$sparkle_version"/Updater.app/Contents/Resources/*.lproj(N/); do
  case "${sparkle_lproj:t}" in
    Base.lproj|en.lproj|zh_CN.lproj|zh_TW.lproj|ja.lproj|ko.lproj|es.lproj) ;;
    *) rm -rf "$sparkle_lproj" ;;
  esac
done
cp "$project_dir/Info.plist" "$app/Contents/Info.plist"
if [[ "$configuration" != release || -n "$variant" || "$release_signing" == false ]]; then
  # Even if the source includes the production public key, dev and locally signed builds must not be replaced by release updates.
  plutil -remove SUFeedURL "$app/Contents/Info.plist"
  plutil -remove SUPublicEDKey "$app/Contents/Info.plist"
elif [[ "$universal" == false ]]; then
  # Single-architecture release bundles point directly at their matching architecture feed.
  feed_url="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Info.plist")"
  if [[ "$feed_url" != */appcast.xml ]]; then
    print -u2 "Info.plist 的 SUFeedURL 必须以 /appcast.xml 结尾。"
    exit 1
  fi
  /usr/libexec/PlistBuddy -c "Set :SUFeedURL ${feed_url%/appcast.xml}/appcast-$app_arch.xml" "$app/Contents/Info.plist"
fi
if [[ -n "$variant" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_identifier" "$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $app_name" "$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleName $app_name" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLName $bundle_identifier" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 seven-$variant" "$app/Contents/Info.plist"
fi
for localization in "$project_dir/Sources/Seven/Localization/"*.lproj; do
  cp -R "$localization" "$app/Contents/Resources/"
done
if [[ "$configuration" == release ]]; then
  for strings_file in "$app/Contents/Resources/"*.lproj/*.strings(N) "$app/Contents/Resources/"*.lproj/*.stringsdict(N); do
    binary_file="$tmp_dir/strings.plist"
    plutil -convert binary1 -o "$binary_file" "$strings_file"
    if (( $(stat -f %z "$binary_file") < $(stat -f %z "$strings_file") )); then
      mv -f "$binary_file" "$strings_file"
    else
      rm -f "$binary_file"
    fi
  done
fi
cp "$compiled_assets/Assets.car" "$project_dir/Resources/AppIcon.icns" "$app/Contents/Resources/"
# Distribute the statically linked Markdown parser's license with the app.
licenses="$app/Contents/Resources/Licenses"
mkdir -p "$licenses"
cp "$project_dir/.build/checkouts/swift-cmark/COPYING" "$licenses/swift-cmark-COPYING.txt"
# (N) allows a file pattern to match nothing without zsh raising "no matches found"; treat only a zero total as an error.
brand_icons=("$project_dir/Resources/BrandIcons/"*.(png|svg|webp)(N))
if (( ${#brand_icons} == 0 )); then
  print -u2 "No brand icons found in Resources/BrandIcons."
  exit 1
fi
cp "${brand_icons[@]}" "$app/Contents/Resources/BrandIcons/"
chmod 755 "$app/Contents/MacOS/Seven"
codesign "${signing_arguments[@]}" "$sparkle_version/Autoupdate"
codesign "${signing_arguments[@]}" "$sparkle_version/Updater.app"
codesign "${signing_arguments[@]}" "$framework"
codesign "${signing_arguments[@]}" --entitlements "$project_dir/Seven.entitlements" --identifier "$bundle_identifier" "$app"
codesign --verify --deep --strict --verbose=2 "$app"

if [[ -e "$output_app" || -L "$output_app" ]]; then
  mv "$output_app" "$tmp_dir/previous.app"
fi
mv "$app" "$output_app"
print "$output_app"
