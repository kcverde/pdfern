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

## Milestone 3 recognition review

Gemini 4 Neon reviewed OCR, search, searchable export and template reuse. The review identified panel state that could survive closing Fields, collisions between blank templates and existing answers, accent handling after reopening, and premature empty search results. The reader now resets placement and preview state on panel changes, checks template overlap, respects manual text placement and merges recognized matches in page order. Native search and recognized search both accept unaccented queries.

The worker now cancels active Vision requests, reuses completed language results and masks native text with padding in page coordinates. The searchable writer avoids duplicating recognized lines under edited answers and checks text survival in the final file. Annotated documents still require compatible permissions and form features. A rotated crop initially showed a difference in the original heading after the page was normalized. Preserving media, crop and rotation fixed that difference on the sample.

The Mac test suite passed 26 tests. The independent probe verified bilingual extraction and matching Poppler renders at 96 dpi on three samples. Automated checks exercised the field drag logic and template workflow. Physical dragging, Save panel use and an installed-app walkthrough remain manual verification gaps.

## Milestone 4 profile and signature review

Gemini 4 Neon identified sign-only draft loss, the possibility of offering a temporary fact for profile learning after relaunch, stale suggestions across windows, and signing preview and date edge cases. The editor now retains signature-only drafts, tracks temporary provenance after stripping excerpts, rebuilds candidates when sources change, and separates the saved-signature picker from the destination for new reusable marks.

Native tests cover the eight-field review example, a real PDF reference, scan-based review, temporary facts across relaunch, profile revisions and isolation, signature-only recovery, multiple placements, image and drawn ink, invalidation, and a hosted reader inspector. The independent probes check four signed editable and flat outputs and three searchable outputs. A complete installed-app walkthrough with the actual file pickers, Keychain prompts and physical trackpad drawing remains unverified.

## Milestone 5 document tools

Gemini 4 Neon reviewed markup, organization, split view and Ask. The review identified PDF appearance serialization, selection scope, linked fields, output validation, range resets and pane targeting as areas to correct. A Poppler warning independently reproduced the invalid default appearance of a note. The revised writer emits a PDF string and the rendering check now passes without that warning.

The organizer transforms widgets as a group for each source and independent duplicate. The tests exercise reordered shared widgets with fractional crop coordinates, separate fields on duplicated pages and rejection of incomplete linked widget families. Additional tests cover markup history, signature invalidation, encrypted output and a hosted split window. A simulated provider verified that the default offline gate blocks requests. The local Apple model returned an exact quote and page in a synthetic guided-generation check. Cloud API formats were tested with fixtures, without live paid requests.

Remaining checks include physical gestures, native file dialogs and Keychain interaction on the installed build, Intel hardware, older macOS, large batches, and live provider accounts. Page assembly should be reviewed before relying on complex forms or document navigation.

## AI Autofill review

Gemini 4 Neon reviewed the 0.5.1 Autofill flow. Changes following review included separating document edits from save callbacks, checking recognition revisions, preventing duplicate cloud sends, excluding unlabeled scans and sensitive fields, and matching complete spans rather than substrings inside contact details. AI-only matches remain individually reviewable and never enable bulk acceptance. A partial postcode for a combined State and ZIP field stays in the review panel.

Two Apple Intelligence tests ran on this Mac using fictional data. One covered a bare name, a written birth date and an address with the postal code before the city. The second matched a name and city in prose that the rule-based matcher could not parse. Separate tests exercised rejected fabricated values, unselected source IDs, changed documents, cancellation, cleared previews, private session evidence, legacy review decoding and the three cloud request formats. No live cloud accounts were used.

## Milestone 6 · Sensitive exports

Gemini Neon reviewed the staging, writer, verifier and approval code. The revised implementation runs unmasked Vision recognition during redaction search, handles combining accents and fractional edges, checks page units, keeps rejected hits available and limits local suggestion batches. A separate actor renders review pages. Saving is compiled out of the standard Release build. An explicit evaluation build can save synthetic test copies. The independent security assessment required for general use remains open.

On the M3 Pro Mac with 18 GiB of memory running macOS 27.2.1, the native test suite passed 70 tests. This included a real Apple Intelligence call with a fictitious email address, keyboard box placement in a hosted inspector, readable adjustment controls, encrypted pre-redaction draft recovery, restored undo history, stale approval rejection, and mutated streams, resource names, operators, xref and trailing revisions. The independent probe passed all four right-angle rotations and a scan with incorrect embedded OCR. The latter used the visible OCR result itself to mask the line and preserved a second unmarked page.

The Debug reader benchmark timed file open through a hosted render of a synthetic 10-page text PDF. The first open in the final suite took 228 ms and p95 over 20 warm opens was 225 ms. An earlier focused run measured 495 ms and 661 ms respectively. The 300-page mixed PDF used alternating text and scanned artwork. The final suite measured 1 ms p95 for page jumps and synchronous window display, 290 ms for native search including debounce and under 1 ms to return from close with recognition started. Peak resident memory for the entire test process was 464 MiB. The numbers exclude application launch and do not measure smooth scrolling, background cancellation latency or peak memory of large redaction exports.

The hosted test sends ⌘K and reads visible labels through Vision. In-process accessibility enumeration did not expose SwiftUI's control tree in this test host. Spoken VoiceOver output, physical keyboard and pointer navigation, the installed Save panel, macOS 14 and Intel hardware still need hands-on validation.

## Milestone 7 · Release readiness

Gemini Neon reviewed the Autofill changes, distribution boundary and remaining sensitive-export risks. The resulting fixes cover repeated-widget labels, written month round trips, field eligibility counts, keyboard navigation, visible-page tracking and the distinction between signing the update archive and signing its feed. Both signatures are checked independently against the public key in the application. Controls use ⌃⌘↑ and ⌃⌘↓ so ⇧⌘↑ and ⇧⌘↓ remain available for text selection.

The final native run on the M3 Pro passed 77 tests. The hosted inspector tests exercised navigation, Escape, opening field adjustment, and snapshot invalidation on a language change. UI attachments showed the Autofill and Review controls in increased-contrast dark and standard light appearances. The hosted screenshots omit PDFKit’s page layer. They provide no evidence about page rendering, which the separate PDF probes check. VoiceOver was off and the runner lacked accessibility permissions. No settings were changed. Spoken feedback, physical input and older hardware still need hands-on validation.

A synthetic six-field form used printed English and Spanish captions, opaque field IDs, a PIN and a prefilled city. The four eligible targets required review. The date converted to the printed order, and a manual override survived a new proposal. The 300-page benchmark returned its expected native search results in 265 ms including debounce. Warm p95 for the separate 10-page in-process open was 224 ms in that run. Timing excludes launching the app. Xcode flagged a scheduling warning during the existing toolbar test’s Vision OCR check.

The [redaction assessment checklist](Redaction-assessment.md) records the remaining external review. The evaluation preview now decodes and hashes the actual image stream, requires approval for every page of the exact preview and compares staged bytes with the verified buffer before exclusive delivery. The runtime still relies on Apple PDF rendering, with independent engines exercised in development. Search does not cover every hidden representation or attachment.

The [distribution rehearsal](Distribution.md) exercises the signed update path separately from both local disk images. The fixture uses an ephemeral key and a reserved host. The update verifier rejected both a modified ZIP and a modified feed. No Developer ID Application identity was present. A real notarization, publication and installed update transition remain outstanding.
