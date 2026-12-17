# Redaction assessment · 0.7.0

**Decision · Keep permanent redaction unavailable in standard builds.** The evaluation path is for synthetic material. The automated checks below provide evidence for an independent security assessor. An assessor still needs to examine the implementation, test additional documents of their choosing and report a disposition for the exact release candidate.

## Boundary under review

The protected object is a newly written, deliberately image-only copy of every visible page with the approved regions overwritten. Assume the recipient can decompress every stream, inspect revisions and alternate representations, and extract every pixel. The source, Recents, encrypted working copy, undo history, the current clipboard and anything shared before marking remain separate. Discovery and OCR can miss information. A correct export cannot erase an unmarked occurrence or prevent inference from surrounding context.

## Reproduce with fictional data

```sh
xcodebuild -project PDFern.xcodeproj -scheme PDFern -destination 'platform=macOS' -derivedDataPath .build/Xcode test -only-testing:PDFernTests/RedactionTests
./Scripts/check-redaction.sh
./Scripts/build-reader.sh
./Scripts/build-reader.sh --evaluate-redaction
./Scripts/check-installers.sh
```

The independent probe needs qpdf, Poppler and a Python environment with pypdf, ReportLab and Pillow. Use the printed run directory for analysis. Inspect the rendered pages and the extracted images separately. The installed builds share the same working-copy store. Use fresh fictional paths for each scenario.

| Risk | Repeatable evidence | Additional independent checks |
| --- | --- | --- |
| Residual content | The four-page fixture includes hidden text, comments, widgets, optional content, an embedded source, a thumbnail and prior revisions. The checker inspects the object graph, text and pixels. | Try independent parsers, object streams, malformed revisions, nested forms, alternate images, unusual transparency and optional-content configurations. |
| Misplaced mask | Rotations, cropped text, fractional bounds, a negative origin, overlapping masks and an unmarked control page. Unsupported physical units are rejected. | Inspect anti-aliased edges, tiny marks, unusual page dimensions, multiple display scales and near-limit files. Verify the review image against extracted pixels. |
| Mismatched search | A false hidden heading overlays different raster text. The visible OCR hit drives the mask. | Try wrong scripts, multi-column text, glyph substitutions and scanned writing. Check partial OCR and inaccessible matches have clear warnings. |
| Unsupported output | Tests change image bytes, stream boundaries, drawing operators, references, xref and trailing data. | Independently mutate alternate encodings and object graphs. Confirm verification failure, cancellation, disk-full and destination races never release a partial copy. |
| Stale approval | Tests exercise draft migration, undo, redo, revision checks and blocked ordinary output. | Try real dialogs, native print commands, split panes, resuming after crash and simultaneous edits or source replacement. Check refusal of stale review and failure recovery. |
| Distribution | Standard and evaluation images are compared to their intended builds. The signed update path excludes the evaluation flag. | Confirm no hidden save action in standard or signed artifacts, and verify isolation of staging, logs, network activity and temporary files. |

Record the commit, tool versions, OS and hardware, input and output hashes, failing cases and remediations. Any recoverable marked pixels, hidden source material or bypass of approval or verification blocks release. Retain the current gate until the independent report is reviewed.
