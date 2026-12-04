#!/bin/zsh
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
bundle="${1:-$project/build/InTime.app}"
if [[ -e "$bundle" ]]; then
    print -u2 "输出位置已有文件。请选择新的输出路径。"
    exit 1
fi

architecture="${CALENDAR_TIME_ARCH:-universal}"
case "$architecture" in
    universal) architectures=(arm64 x86_64) ;;
    arm64|x86_64) architectures=("$architecture") ;;
    *) print -u2 "支持的架构为 universal、arm64 或 x86_64。"; exit 1 ;;
esac

mkdir -p "$(dirname "$bundle")"
staging="$(mktemp -d "$(dirname "$bundle")/.calendar-time-build.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

candidate="$staging/InTime.app"
mkdir -p "$candidate/Contents/MacOS" "$candidate/Contents/Resources"
info="$candidate/Contents/Info.plist"
resources="$candidate/Contents/Resources"
cp "$project/源码/Info.plist" "$info"
# Compile the same artwork into an asset catalog and include the standalone icon.
catalog="$staging/Icons.xcassets"
mkdir -p "$catalog"
print -r -- '{"info":{"author":"xcode","version":1}}' > "$catalog/Contents.json"
xcrun iconutil -c iconset "$project/源码/InTime.icns" -o "$staging/InTime.iconset"
mv "$staging/InTime.iconset" "$catalog/InTime.appiconset"
cp "$project/源码/InTime.appiconset.json" "$catalog/InTime.appiconset/Contents.json"
xcrun --sdk macosx actool --compile "$resources" --platform macosx --target-device mac \
    --minimum-deployment-target "$(plutil -extract LSMinimumSystemVersion raw "$info")" \
    --app-icon InTime --output-partial-info-plist "$staging/IconInfo.plist" "$catalog"
test -s "$resources/Assets.car"
cp "$project/源码/InTime.icns" "$resources/InTime.icns"
if [[ -n "${CALENDAR_TIME_BUNDLE_ID:-}" ]]; then
    plutil -replace CFBundleIdentifier -string "$CALENDAR_TIME_BUNDLE_ID" "$info"
fi
plutil -lint "$info"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
binaries=()
for arch in "${architectures[@]}"; do
    binary="$staging/CalendarTime-$arch"
    xcrun swiftc -O -swift-version 5 -sdk "$sdk" -target "$arch-apple-macosx14.0" \
        "$project/源码/ActivityModel.swift" \
        "$project/源码/FocusReminder.swift" \
        "$project/源码/TimeManager.swift" \
        "$project/源码/PlanningLayout.swift" \
        "$project/源码/PlanningView.swift" \
        "$project/源码/CalendarTimeApp.swift" \
        -o "$binary"
    binaries+=("$binary")
done

executable="$candidate/Contents/MacOS/CalendarTime"
if (( ${#binaries[@]} == 1 )); then
    cp "${binaries[1]}" "$executable"
else
    xcrun lipo -create "${binaries[@]}" -output "$executable"
fi

identity="${CALENDAR_TIME_SIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
    codesign --force --sign - "$candidate"
else
    codesign --force --sign "$identity" --options runtime --timestamp "$candidate"
fi
codesign --verify --strict "$candidate"
mv "$candidate" "$bundle"
print "$bundle"
