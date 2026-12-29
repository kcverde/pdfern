#!/bin/bash
# Keep the signed updater out of all ordinary, test and redaction-evaluation builds.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  --rehearse) live=false ;;
  --notarize) live=true ;;
  *) echo "Usage: $0 --rehearse | --notarize" >&2; exit 2 ;;
esac
mkdir -p .build/toolchain
if $live; then
  : "${PDFERN_IDENTITY:?Set the full Developer ID Application identity}"
  : "${PDFERN_NOTARY_PROFILE:?Set the notarytool Keychain profile name}"
  : "${PDFERN_UPDATE_BASE:?Set the HTTPS directory for appcast.xml and archives}"
  [[ "$PDFERN_IDENTITY" == 'Developer ID Application: '* ]] || exit 2
  security find-identity -v -p codesigning | grep -Fq "\"$PDFERN_IDENTITY\"" || {
    echo "Missing Developer ID Application identity" >&2; exit 1;
  }
  [[ "$PDFERN_UPDATE_BASE" =~ ^https://[a-zA-Z0-9.-]+/([a-zA-Z0-9_-]+/)*$ ]] || exit 2
fi
[[ -f .build/toolchain/libqpdf.a && -f .build/toolchain/libjpeg.a ]] || ./Scripts/prepare-pdf-tools.sh

# Verify the archive on every invocation and unpack into a fresh private staging area.
source Scripts/temporary-run.sh
archive="$PWD/.build/toolchain/sparkle-2.11.0/Sparkle.tar.xz"
mkdir -p "$(dirname "$archive")" "$run/vendor" "$run/output"
if [[ ! -f "$archive" ]]; then
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 \
    https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz -o "$run/download"
  archive="$run/download"
fi
echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $archive" | shasum -a 256 -c -
if [[ "$archive" == "$run/download" ]]; then
  mv "$archive" .build/toolchain/sparkle-2.11.0/Sparkle.tar.xz
  archive=.build/toolchain/sparkle-2.11.0/Sparkle.tar.xz
fi
tar xf "$archive" -C "$run/vendor"
bin="$run/vendor/bin"
if $live; then
  base="$PDFERN_UPDATE_BASE"
  public="$("$bin/generate_keys" --account com.kverde.PDFern -p)"
  signing=(--timestamp --sign "$PDFERN_IDENTITY")
else
  base="https://updates.invalid/"
  # Throwaway fixture in process memory, never imported into Keychain or passed via argv.
  read -r public seed < <(xcrun swift -module-cache-path .build/modules -e '
    import CryptoKit
    let key = Curve25519.Signing.PrivateKey()
    print(key.publicKey.rawRepresentation.base64EncodedString(),key.rawRepresentation.base64EncodedString())')
  signing=(--timestamp=none --sign -)
fi
[[ "$public" =~ ^[a-zA-Z0-9+/]{43}=$ ]] || exit 1
xcodebuild -project PDFern.xcodeproj -scheme PDFern -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$run/DerivedData" CODE_SIGNING_ALLOWED=NO \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=SIGNED_UPDATES FRAMEWORK_SEARCH_PATHS="$run/vendor" \
  LD_RUNPATH_SEARCH_PATHS='@executable_path/../Frameworks' build
app="$run/PDFern.app"
ditto "$run/DerivedData/Build/Products/Release/PDFern.app" "$app"
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$run/vendor/Sparkle.framework" "$framework"
cp "$run/vendor/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
info="$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
plutil -insert SUFeedURL -string "${base}appcast.xml" "$info"
plutil -insert SUPublicEDKey -string "$public" "$info"
for setting in SUEnableInstallerLauncherService SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
  plutil -insert "$setting" -bool YES "$info"
done
for setting in SUEnableAutomaticChecks SUAutomaticallyUpdate SUEnableSystemProfiling SUAllowsPackageUpdates SUEnableJavaScript SUAllowsKeyRotationBeforeExtraction; do
  plutil -insert "$setting" -bool NO "$info"
done
plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$info"
entitlements="$run/entitlements.plist"
cp PDFern/PDFern.entitlements "$entitlements"
plutil -insert 'com\.apple\.security\.temporary-exception\.mach-lookup\.global-name' \
  -json '["com.kverde.PDFern-spks","com.kverde.PDFern-spki"]' "$entitlements"
helpers="$framework/Versions/B"
for part in "$helpers"/XPCServices/*.xpc "$helpers/Autoupdate" "$helpers/Updater.app" "$framework"; do
  codesign --force --options runtime "${signing[@]}" "$part"
done
codesign --force --options runtime --entitlements "$entitlements" "${signing[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
archs="$(lipo -archs "$app/Contents/MacOS/PDFern")"
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
otool -L "$app/Contents/MacOS/PDFern" | grep '@rpath/Sparkle.framework'
for arch in arm64 x86_64; do
  labels="$(strings -arch "$arch" "$app/Contents/MacOS/PDFern" | grep -E 'Approve & Save Test Copy|Saving is disabled in this build|Check for Updates')"
  [[ "$labels" == *"Check for Updates"* && "$labels" == *"Saving is disabled in this build"* && "$labels" != *"Approve & Save Test Copy"* ]]
done

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$PDFERN_NOTARY_PROFILE" --wait --output-format plist > "$2"
  [[ "$(plutil -extract status raw "$2")" == Accepted ]] || { plutil -p "$2" >&2; exit 1; }
}
if $live; then
  ditto -c -k --keepParent "$app" "$run/submission.zip"
  notarize "$run/submission.zip" "$run/app-result.plist"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose "$app"
fi
out="$run/output"
ditto -c -k --keepParent "$app" "$out/PDFern-$version.zip"
# Sparkle caches entire extracted apps. Isolate only this tool's cache.
mkdir -p "$run/home/Library/Caches"
if $live; then
  CFFIXED_USER_HOME="$run/home" "$bin/generate_appcast" --account com.kverde.PDFern --download-url-prefix "$base" "$out"
else
  printf '%s\n' "$seed" | CFFIXED_USER_HOME="$run/home" "$bin/generate_appcast" --ed-key-file - --download-url-prefix "$base" "$out"
  unset seed
fi
xcrun swift -module-cache-path .build/modules Scripts/verify-update.swift "$run"
if $live; then
  mkdir "$run/install"
  ditto "$app" "$run/install/PDFern.app"
  ln -s /Applications "$run/install/Applications"
  image="$out/PDFern-$version.dmg"
  hdiutil create -quiet -volname PDFern -srcfolder "$run/install" -format UDZO "$image"
  codesign "${signing[@]}" "$image"
  notarize "$image" "$run/image-result.plist"
  xcrun stapler staple "$image"
  xcrun stapler validate "$image"
  hdiutil verify -quiet "$image"
  mkdir -p release/notarized
  destination="$(mktemp -d "$PWD/release/notarized/PDFern-$version.XXXXXX")"
  mv "$image" "$out/PDFern-$version.zip" "$out/appcast.xml" "$destination/"
  echo "Notarized artifacts for manual publication in $destination"
else
  echo "Local rehearsal only. Temporary artifacts will be removed."
fi
