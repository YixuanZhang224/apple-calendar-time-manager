#!/bin/zsh
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
applications="$HOME/Applications"
destination="$applications/苹果日历时间管理.app"
mkdir -p "$applications"
staging="$(mktemp -d "$applications/.calendar-time.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

bundle="$staging/苹果日历时间管理.app"
CALENDAR_TIME_ARCH="$(uname -m)" "$project/构建.sh" "$bundle"
expected_id="$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")"

if [[ -e "$destination" ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" != "$expected_id" ]]; then
        print -u2 "目标位置有其他同名应用，安装已停止。"
        exit 1
    fi
    # Preserve the installed bundle directory for Finder aliases and login items.
    previous="$staging/previous-contents"
    mv "$destination/Contents" "$previous"
    if ! mv "$bundle/Contents" "$destination/Contents"; then
        mv "$previous" "$destination/Contents"
        exit 1
    fi
    if ! codesign --verify --strict "$destination"; then
        mv "$destination/Contents" "$staging/failed-contents"
        mv "$previous" "$destination/Contents"
        exit 1
    fi
else
    mv "$bundle" "$destination"
fi
print "$destination"
