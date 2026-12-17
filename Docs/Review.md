# PDFern · Independent design review

Gemini 4 Neon reviewed the specification, design, vector mark, interactive reference and initial two-line Swift experiment on 17 December 2026. This is a summary of the findings and resulting project decisions. It is not a security certification or an assessment of running app code.

**Keep the review focused on the exceptions.** A user with six supported answers, two competing addresses and one missing plate should only need to investigate the address and the plate. Acceptance, signing and profile learning remain separately authorized.

| Concern | Decision and evidence |
| --- | --- |
| PDFKit portability | Test real form fields and scans before committing to an export writer. The new [Northbank experiment](Engineering.md#form-interoperability-experiment) reproduced an output warning despite a clean visual result. Complex fields and mixed pages remain open tests. |
| Permanent redaction | Differentiate staged redactions from markup. Specify an in-app verifier independent of the export writer. Keep permanent redaction unavailable until the [release gate](Engineering.md#redaction-release-gate) passes. |
| Fast, private opening | Store lightweight recent entries. Promote to an encrypted working copy on first edit. Distinguish files with identical bytes. |
| Sign-only and offline workflows | Permit intentional blanks and signing without Autofill. Define a useful offline baseline with no model. Require separate approval to send raw profile excerpts. |
| Small-scale clarity | Center the sheet, simplify the mark at small sizes, and use a triangular warning symbol in the demo. Check the Dock rendering once the native target exists. |

The HTML study illustrates one required-field application. It has a strict approval sequence for this example. The native spec governs other document types. The reviewer recommended starting with the reader milestone while retaining the compatibility and safety gates above.

## Milestone 1 reader review

Gemini 4 Neon reviewed the initial native reader on 17 December 2026. A live check also reproduced an empty system Recents list and misplaced keyboard focus on first Find. The reader now uses encrypted app-owned bookmarks, holds read access for the life of the reader or preview, and focuses the search field when its panel appears. Pending searches wait for the preceding find to finish. Closing discards pending work.

The review also led to read-only checks on nearby pages, two-page navigation fixes, symlink handling, keyboard shortcut changes, search result highlighting and separate resource names for the icon and logo. The first native build crashed on automatic scaling because the PDF view was its own delegate. The reader now owns that delegate role. The native tests exercise opening and scaling both samples.

The release was exercised on an Apple silicon Mac running macOS 27.2.1, including opening through Launch Services and ⌘O, first Find, cycling results, thumbnails, Fit Page, quitting and reopening the scan from Recents. PDFKit found two instances of “Northbank” on the scan on this system. This does not establish OCR coverage across devices. The oldest target OS, Intel hardware, physical drag-and-drop, cold-start p95 and 300-page mixed-file performance still need verification.

## Milestone 2 working-copy review

Gemini 4 Neon reviewed the working copy and export code. Changes following review included handling an empty draft directory during key creation, preserving edits when the external PDF changes, recovering from a failed save without trapping the user at quit, checking printable widgets and rejecting unsupported rotations before editing. The generated-output correction now handles free entries, nonzero generations and alternate line endings in classic cross-reference tables.

Native tests cover editing, undo and redo across reopen, a hosted PDF window, source identity, save failure, discarded drafts, lost sources and both exports. Automated desktop interaction was unavailable for the final release, so the Save panel, keyboard focus and complete installed-app workflow still need a manual check. Other open checks include older macOS releases, complex forms, Unicode font coverage and external volumes.
