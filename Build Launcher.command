#!/bin/bash
# Finder can run this independently on an existing WinMac installation.
set -euo pipefail
cd "$(dirname "$0")"
src=tools/macos/launcher
<<<<<<< HEAD
version=$(awk -F'"' '/^version = "/ {print $2; exit}' Cargo.toml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid Cargo workspace version" >&2; exit 1; }
=======
>>>>>>> d629a6f (mac: add native WinMac launcher with guided setup, lighting controls and support)
bundle=WinMac.app/Contents
work=target/launcher
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$work/WinMac.iconset"
export CLANG_MODULE_CACHE_PATH="$PWD/target/launcher-cache"
<<<<<<< HEAD
swiftc -target arm64-apple-macosx15.0 -O "$src"/{Launch,Bindings,Controls,Update,Session,Style,SetupGuide,DualSense,App,CommunityModel,Community}.swift -o "$work/WinMac"
=======
swiftc -target arm64-apple-macosx15.0 -O "$src"/{Launch,Session,Style,SetupGuide,App}.swift -o "$work/WinMac"
>>>>>>> d629a6f (mac: add native WinMac launcher with guided setup, lighting controls and support)
swift "$src/Icon.swift" "$work/WinMac.iconset"
iconutil -c icns "$work/WinMac.iconset" -o "$bundle/Resources/WinMac.icns"
# Reflect changes to documented switches and script defaults on each build.
LC_ALL=C grep -Eoh 'WINMAC_[A-Z0-9_]+|WINEMSYNC' \
    tools/macos/{repro-native,play-main-mac,rays,rays-compute,winmac}.sh \
<<<<<<< HEAD
    tools/macos/launcher/CommunityModel.swift \
    tools/macos/sets/16gb.txt docs/{tuning,macos,macos-arm64}.md winmac.example.toml |
    LC_ALL=C sort -u > "$bundle/Resources/switches.txt"
cp "$src"/{update.sh,mirror-update.sh,mirrors.txt,release-signers.txt} "$bundle/Resources/"
cp "$src/Info.plist" "$bundle/"
plutil -replace CFBundleShortVersionString -string "$version" "$bundle/Info.plist"
=======
    tools/macos/sets/16gb.txt docs/{tuning,macos}.md winmac.example.toml |
    LC_ALL=C sort -u > "$bundle/Resources/switches.txt"
cp "$src/Info.plist" "$bundle/"
>>>>>>> d629a6f (mac: add native WinMac launcher with guided setup, lighting controls and support)
mv -f "$work/WinMac" "$bundle/MacOS/"
codesign --force --sign - WinMac.app
echo "Open WinMac.app next to setup.sh to play."
