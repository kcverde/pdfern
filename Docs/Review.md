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
