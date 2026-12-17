#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
run="$(mktemp -d "$PWD/.build/recognition.XXXXXX")"
echo "$run"
swiftc -O -module-cache-path .build/modules PDFern/{WorkingCopy,Markup,RecentStore,Profiles,Autofill,FormDate,Signature,Export,PDFKitOutput,Recognition,BlankField,SearchablePDF}.swift Experiments/RecognitionProbe.swift -o "$run/probe"
"$run/probe" "$run"
for name in Mixed Rotated Northbank-Scan; do
  source="$run/$name.pdf"
  if [[ "$name" == Northbank-Scan ]]; then source="Reference/Northbank-Scan.pdf"; fi
  copy="$run/$name-searchable.pdf"
  qpdf --check "$copy"
  pdftotext -layout "$copy" "$run/$name.txt"
  pdftoppm -cropbox -r 96 -singlefile "$source" "$run/$name-before"
  pdftoppm -cropbox -r 96 -singlefile "$copy" "$run/$name-after"
  cmp "$run/$name-before.ppm" "$run/$name-after.ppm"
done
grep -qi "Annual visitor pass" "$run/Rotated.txt"
grep -qi "Dirección de correo" "$run/Rotated.txt"
grep -qi "Annual visitor pass" "$run/Mixed.txt"
grep -qi "Dirección de correo" "$run/Mixed.txt"
test "$(grep -o 'Embedded heading' "$run/Mixed.txt" | wc -l)" -eq 1
grep -qi 'License plate' "$run/Northbank-Scan.txt"
