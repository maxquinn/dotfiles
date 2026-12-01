#!/bin/sh
set -eu

cd "$(dirname "$0")"
destination="$HOME/Applications/Neovim in Rex.app"
stage=$(/usr/bin/mktemp -d)
trap '/bin/rm -rf "$stage"' EXIT
bundle="$stage/Neovim in Rex.app"

/usr/bin/plutil -lint Info.plist
/bin/mkdir -p "$bundle/Contents/MacOS" "$HOME/Applications"
/bin/cp Info.plist "$bundle/Contents/Info.plist"
/usr/bin/xcrun swiftc -O Launcher.swift -o "$bundle/Contents/MacOS/NeovimInRex"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/ditto "$bundle" "$destination"
/usr/bin/codesign --verify "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
printf 'Installed %s\n' "$destination"
