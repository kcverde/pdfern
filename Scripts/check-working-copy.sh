#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
run="$(mktemp -d "$PWD/.build/working-copy.XXXXXX")"
echo "$run"
swiftc -module-cache-path .build/modules PDFern/{WorkingCopy,RecentStore,Export,PDFKitOutput,BlankField,Recognition}.swift Experiments/WorkingCopyProbe.swift -o "$run/probe"
"$run/probe" "$run"
cd "$run"
for file in *.pdf; do
  qpdf --check "$file" >/dev/null
  qpdf --json --json-key=acroform "$file" > "$file.json"
  pdftoppm -scale-to 1100 -png -singlefile "$file" "$file" 2>"$file.log"
  pdftotext "$file" "$file.txt" 2>>"$file.log"
  if [[ -s "$file.log" ]]; then cat "$file.log"; exit 1; fi
  grep -q Fern4827 "$file.txt"
done
python3 - <<'PY'
import json
def fields(file):
    return json.load(open(file+'.pdf.json'))['acroform']['fields']
editable = fields('Form-editable')
assert len(editable) == 8
values = {f['fullname']: f['value'] for f in editable}
assert values['fullName'] == 'u:Maya Chen' and values['plate'] == 'u:ABC 123'
for file in ['Form-flat', 'Scan-flat']:
    assert not fields(file)
for kind in ['editable','flat']:
    text = open('Form-'+kind+'.pdf.txt').read()
    assert 'Maya Chen' in text and 'ABC 123' in text
print('Independent PDF checks passed')
PY
