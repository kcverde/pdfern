#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
run="$(mktemp -d "$PWD/.build/redaction.XXXXXX")"
echo "$run"
python="${PYTHON:-python3}"
"$python" Experiments/redaction_cases.py make "$run"
qpdf --check "$run/trial.pdf"
swiftc -O -module-cache-path .build/modules \
  PDFern/{WorkingCopy,Markup,RecentStore,Profiles,Autofill,FormDate,Signature,Export,PDFKitOutput,BlankField,Recognition,RedactionSearch,RedactedPDF,RasterVerifier}.swift \
  Experiments/RedactionProbe.swift -lz -o "$run/probe"
"$run/probe" "$run"
qpdf --check "$run/offset-copy.pdf"
qpdf --check "$run/checked.pdf"
qpdf --check "$run/copy.pdf"
qpdf --json "$run/copy.pdf" > "$run/graph.json"
pdftotext -nopgbrk "$run/copy.pdf" "$run/text.txt"
pdfimages -png "$run/copy.pdf" "$run/image"
pdftoppm -r 216 -png "$run/copy.pdf" "$run/render"
"$python" Experiments/redaction_cases.py verify "$run"
