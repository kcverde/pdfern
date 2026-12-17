#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
lib="$PWD/.build/toolchain"
[[ -f "$lib/libqpdf.a" ]] || ./Scripts/prepare-pdf-tools.sh
run="$(mktemp -d "$PWD/.build/tools.XXXXXX")"
echo "$run"
xcrun clang++ -fobjc-arc -std=c++20 -I "$lib/qpdf-12.4.3/include" -c Native/PDFTools.mm -o "$run/bridge.o"
swiftc -module-cache-path .build/modules -import-objc-header Native/PDFTools.h \
  PDFern/{WorkingCopy,Markup,RecentStore,Profiles,Autofill,FormDate,Signature,Export,PDFKitOutput,BlankField,Recognition,PageBook}.swift \
  Experiments/ToolsProbe.swift "$run/bridge.o" "$lib/libqpdf.a" "$lib/libjpeg.a" -lc++ -lz -o "$run/probe"
"$run/probe" "$run"
cd "$run"
test "$(qpdf --show-npages images.pdf)" -eq 2
for file in small.pdf markup-editable.pdf markup-flat.pdf images.pdf; do
  qpdf --check "$file"
  pdftoppm -scale-to 960 -singlefile -png "$file" "$file" 2>"$file.log"
  if [[ -s "$file.log" ]]; then cat "$file.log"; exit 1; fi
done
qpdf --password=Synthetic-123 --check protected.pdf
pdftoppm -upw Synthetic-123 -scale-to 960 -png protected.pdf protected 2>protected.log
if [[ -s protected.log ]]; then cat protected.log; exit 1; fi
qpdf --password=Synthetic-123 --show-encryption protected.pdf > encryption.txt
grep -q 'R = 6' encryption.txt
grep -q AESv3 encryption.txt
qpdf --password=Synthetic-123 --json --json-key=acroform protected.pdf > forms.json
python3 - <<'PY'
import json
fields=json.load(open("forms.json"))["acroform"]["fields"]
assert len(fields)==16 and len({f["fullname"] for f in fields})==16
assert sum(f["value"]=="u:Maya Chen" for f in fields)==2
PY
pdftotext -upw Synthetic-123 protected.pdf protected.txt
grep -q 'Maya Chen' protected.txt
grep -q 'Review 4057' protected.txt
echo 'Protected assembly and markup checks passed'
