#!/bin/bash
# Verify mounted local artifacts, including the feature boundaries of each executable.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$#:${1:-}" in
  0:|1:--standard) ;;
  *) echo "Usage: $0 [--standard]" >&2; exit 2 ;;
esac

source Scripts/temporary-run.sh
for suffix in "" "-evaluation"; do
  product=".build/Xcode$suffix/Build/Products/Release/PDFern.app"
  version="$(plutil -extract CFBundleShortVersionString raw "$product/Contents/Info.plist")"
  build="$(plutil -extract CFBundleVersion raw "$product/Contents/Info.plist")"
  name="PDFern-$version$suffix"
  image="release/$name.dmg"
  if [[ -f "release/local/$name.dmg" ]]; then image="release/local/$name.dmg"; fi
  ditto -x -k "${image%.dmg}.zip" "$run/zip$suffix"
  diff -qr "$product" "$run/zip$suffix/PDFern.app"
  mountpoint="$run/mount$suffix"
  mkdir "$mountpoint"
  hdiutil attach -nobrowse -readonly -mountpoint "$mountpoint" "$image"
  app="$mountpoint/PDFern.app"
  test "$(readlink "$mountpoint/Applications")" = /Applications
  diff -qr "$product" "$app"
  codesign --verify --strict --deep "$app"
  test ! -e "$app/Contents/Frameworks/Sparkle.framework"
  info="$app/Contents/Info.plist"
  if [[ -z "$suffix" ]]; then
    test "$(plutil -extract CFBundleDocumentTypes.0.LSItemContentTypes.0 raw "$info")" = com.adobe.pdf
    test "$(plutil -extract CFBundleDocumentTypes.0.LSHandlerRank raw "$info")" = Alternate
  elif plutil -extract CFBundleDocumentTypes xml1 -o - "$info" &>/dev/null; then
    echo "Evaluation app declares document handlers" >&2
    exit 1
  fi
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
  detach_image
  echo "Verified $image · build $build · $archs"
  if [[ "${1:-}" == --standard ]]; then break; fi
done
