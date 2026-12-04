#!/bin/zsh
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
applications="$HOME/Applications"
destination="$applications/InTime.app"
legacy="$applications/苹果日历时间管理.app"
mkdir -p "$applications"
staging="$(mktemp -d "$applications/.calendar-time.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT

bundle="$staging/InTime.app"
CALENDAR_TIME_ARCH="$(uname -m)" "$project/构建.sh" "$bundle"
expected_id="$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")"

installed="$destination"
if [[ ! -e "$destination" && -f "$legacy/Contents/Info.plist" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw "$legacy/Contents/Info.plist" 2>/dev/null)" == "$expected_id" ]]; then
    installed="$legacy"
fi

if [[ -e "$installed" ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw "$installed/Contents/Info.plist")" != "$expected_id" ]]; then
        print -u2 "目标位置有其他同名应用，安装已停止。"
        exit 1
    fi
    # Preserve the installed bundle directory for Finder aliases and login items.
    previous="$staging/previous-contents"
    mv "$installed/Contents" "$previous"
    if ! mv "$bundle/Contents" "$installed/Contents"; then
        mv "$previous" "$installed/Contents"
        exit 1
    fi
    if ! codesign --verify --strict "$installed"; then
        mv "$installed/Contents" "$staging/failed-contents"
        mv "$previous" "$installed/Contents"
        exit 1
    fi
    if [[ "$installed" != "$destination" ]]; then
        if [[ -e "$destination" ]] || ! mv "$installed" "$destination"; then
            mv "$installed/Contents" "$staging/failed-contents"
            mv "$previous" "$installed/Contents"
            exit 1
        fi
    fi
else
    mv "$bundle" "$destination"
fi
print "$destination"
