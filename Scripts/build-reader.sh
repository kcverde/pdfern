#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project PDFern.xcodeproj -scheme PDFern -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Xcode build
app=".build/Xcode/Build/Products/Release/PDFern.app"
codesign --verify --strict --verbose=2 "$app"
mkdir -p release
ditto -c -k --keepParent "$app" release/PDFern.zip
echo "Local app: $PWD/$app"
echo "Install archive: $PWD/release/PDFern.zip"
stage="$(mktemp -d "$PWD/.build/installer.XXXXXX")"
ditto "$app" "$stage/PDFern.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname PDFern -srcfolder "$stage" -format UDZO -ov release/PDFern.dmg
hdiutil verify -quiet release/PDFern.dmg
echo "Disk image: $PWD/release/PDFern.dmg"
