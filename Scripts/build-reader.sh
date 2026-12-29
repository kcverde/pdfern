#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  "") suffix=""; conditions=""; plist=PDFern/Info.plist ;;
  --evaluate-redaction) suffix="-evaluation"; conditions="REDACTION_EVALUATION"; plist='$(DERIVED_FILE_DIR)/Development.plist' ;;
  *) echo "Usage: $0 [--evaluate-redaction]" >&2; exit 2 ;;
esac
[[ -f .build/toolchain/libqpdf.a && -f .build/toolchain/libjpeg.a ]] || ./Scripts/prepare-pdf-tools.sh
xcodebuild -project PDFern.xcodeproj -scheme PDFern -configuration Release \
  -destination 'platform=macOS' -derivedDataPath ".build/Xcode$suffix" \
  INFOPLIST_FILE="$plist" SWIFT_ACTIVE_COMPILATION_CONDITIONS="$conditions" build
app=".build/Xcode$suffix/Build/Products/Release/PDFern.app"
codesign --verify --strict --verbose=2 "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
name="PDFern-$version$suffix"
source Scripts/temporary-run.sh
mkdir "$run/install"
ditto -c -k --keepParent "$app" "$run/$name.zip"
ditto -x -k "$run/$name.zip" "$run/install"
diff -qr "$app" "$run/install/PDFern.app"
ln -s /Applications "$run/install/Applications"
hdiutil create -quiet -volname PDFern -srcfolder "$run/install" -format UDZO "$run/$name.dmg"
hdiutil verify -quiet "$run/$name.dmg"
# Never overwrite an archived release or invalidate its published checksums.
out=release
if [[ -e "release/$name.zip" || -e "release/$name.dmg" || -e "release/$name-SHA256.txt" || -e "release/local/$name.dmg" ]]; then
  out=release/local
fi
mkdir -p "$out"
mv "$run/$name.zip" "$run/$name.dmg" "$out/"
echo "Local app: $PWD/$app"
echo "Install archive: $PWD/$out/$name.zip"
echo "Disk image: $PWD/$out/$name.dmg"
