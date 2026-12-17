#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -f .build/toolchain/libqpdf.a && -f .build/toolchain/libjpeg.a ]] || ./Scripts/prepare-pdf-tools.sh
xcodebuild -project PDFern.xcodeproj -scheme PDFern -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode build
app=".build/Xcode/Build/Products/Release/PDFern.app"
codesign --verify --strict --verbose=2 "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
mkdir -p release
ditto -c -k --keepParent "$app" release/PDFern-${version}.zip
echo "Local app: $PWD/$app"
echo "Install archive: $PWD/release/PDFern-${version}.zip"
stage="$(mktemp -d "$PWD/.build/installer.XXXXXX")"
ditto "$app" "$stage/PDFern.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname PDFern -srcfolder "$stage" -format UDZO -ov release/PDFern-${version}.dmg
hdiutil verify -quiet release/PDFern-${version}.dmg
echo "Disk image: $PWD/release/PDFern-${version}.dmg"
