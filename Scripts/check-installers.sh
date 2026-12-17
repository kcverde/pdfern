#!/bin/bash
# Verify mounted local artifacts, including the feature boundaries of each executable.
set -euo pipefail
cd "$(dirname "$0")/.."
for suffix in "" "-evaluation"; do
  source=".build/Xcode$suffix/Build/Products/Release/PDFern.app"
  version="$(plutil -extract CFBundleShortVersionString raw "$source/Contents/Info.plist")"
  build="$(plutil -extract CFBundleVersion raw "$source/Contents/Info.plist")"
  image="release/PDFern-$version$suffix.dmg"
  mount="$(mktemp -d "$PWD/.build/verify-installer.XXXXXX")"
  hdiutil attach -nobrowse -readonly -mountpoint "$mount" "$image"
  trap 'hdiutil detach "$mount"' EXIT
  app="$mount/PDFern.app"
  test "$(readlink "$mount/Applications")" = /Applications
  diff -qr "$source" "$app"
  codesign --verify --strict --deep "$app"
  test ! -e "$app/Contents/Frameworks/Sparkle.framework"
  binary="$app/Contents/MacOS/PDFern"
  archs="$(lipo -archs "$binary")"
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
  for arch in arm64 x86_64; do
    labels="$(strings -arch "$arch" "$binary" | grep -E 'Approve & Save Test Copy|Saving is disabled in this build|Check for Updates')"
    [[ "$labels" != *"Check for Updates"* ]]
    if [[ -z "$suffix" ]]; then
      [[ "$labels" == *"Saving is disabled in this build"* && "$labels" != *"Approve & Save Test Copy"* ]]
    else
      [[ "$labels" == *"Approve & Save Test Copy"* && "$labels" != *"Saving is disabled in this build"* ]]
    fi
  done
  hdiutil detach "$mount"
  trap - EXIT
  echo "Verified $image · build $build · $archs"
done
