#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: $0 [quick|full|TestClass]" >&2
  exit 2
}

[[ $# -le 1 ]] || usage
case "${1-quick}" in
  quick)
    echo "Quick run excludes reader performance, UI text recognition and live Apple Intelligence tests."
    # Keep the keyboard and recovery assertions in the same tests as their optional visual checks.
    export TEST_RUNNER_PDFERN_SKIP_UI_OCR=1
    set -- -skip-testing:PDFernTests/ReaderPerformanceTests \
      -skip-testing:PDFernTests/AutofillAITests/testLiveAppleMatchingOnFictionalForm \
      -skip-testing:PDFernTests/AutofillAITests/testOnDeviceFindsEvidenceBeyondBasicRules \
      -skip-testing:PDFernTests/RedactionTests/testDeviceSuggestionsOnlyReturnSuppliedRegions
    ;;
  full) set -- ;;
  *)
    # Xcode matches case even when the file system doesn't.
    [[ "$1" =~ ^[[:alnum:]_]+Tests$ ]] || usage
    printf '%s\n' PDFernTests/*Tests.swift | grep -Fxq "PDFernTests/$1.swift" || usage
    set -- "-only-testing:PDFernTests/$1"
    ;;
esac

[[ -f .build/toolchain/libqpdf.a && -f .build/toolchain/libjpeg.a ]] || ./Scripts/prepare-pdf-tools.sh
exec xcodebuild -project PDFern.xcodeproj -scheme PDFern -destination 'platform=macOS' \
  -derivedDataPath .build/XcodeTests test "$@"
