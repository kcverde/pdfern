# PDFern · Native architecture and evidence

[Product spec](Product.md) · [Interaction study](../Reference/PDFern.html) · [Swift experiment](../Experiments/PDFProbe.swift)

**Recommendation.** Use Swift, SwiftUI for the shell, AppKit for windows and input, PDFKit for ordinary viewing and compatible PDF operations, Vision for recognition and Core Graphics/Core Text for controlled output. Keep document state, form reasoning and export validation independent of the view. Start with an Xcode macOS app and test target. Proposed minimum is macOS 14 with capability checks for newer recognition and local reasoning features. Confirm against the oldest target Mac before committing.

## Boundaries

| Component | Owns | Rules |
| --- | --- | --- |
| Window and tab coordinator | Recent gallery, native opening, split panes, commands | One active pane and one authoritative session per working copy. Never share a profile implicitly across panes. |
| Document session | Source identity, page order, overlay edits, form states, undo and save generations | Use immutable source bytes. Stable page IDs outlive reordering. No mutable PDF objects passed between actors. |
| Native reader | [PDFView](https://developer.apple.com/documentation/pdfkit/pdfview), thumbnails, outlines, selection, zoom, links | Wrap in SwiftUI. Reuse the view during state updates. Keep the viewport, inspector and document model independently updateable. |
| Form engine | [PDF widgets](https://developer.apple.com/documentation/pdfkit/adding-widgets-to-a-pdf-document), detected areas, templates, alignment and provenance | Prevent duplicate fields. Separate a logical answer from its one or more physical widgets. Validate values against field constraints. |
| Recognition workers | [Vision text recognition](https://developer.apple.com/documentation/vision/vnrecognizetextrequest), language, boxes, reading order and mixed-page index | Render isolated page snapshots in bounded tasks. Prioritize visible pages. Evaluate [Vision document analysis](https://developer.apple.com/videos/play/wwdc2025/272/) on supported systems. Keep a text-and-geometry fallback. |
| Profile vault | Notes, supporting documents, approved facts, signatures, indexes, keys | Encrypt locally and scope retrieval to the selected profile and role. |
| AI coordinator | One local model adapter plus OpenAI, Gemini and Anthropic adapters | Enforce data permissions before constructing requests. Typed outputs, source validation, cancellation and staleness checks. |
| Export worker | Editable, flattened, searchable, image and redacted derivatives | Work from a revision snapshot. Run independent validation before releasing the file. |

### Storage and failure recovery

Use a private Application Support store with opaque IDs. A read-only recent entry needs only a protected bookmark and lightweight metadata. Do not copy every opened document or hash it before first display. On first mutation capture a protected source, then retain an operation log and periodic snapshots. Assign each working copy its own UUID. Resolve bookmarks, compare file-resource identity where available and verify a SHA-256 digest in the background. Matching content alone never merges distinct files. Treat missing identity, stale access and changed content as cases requiring explicit recovery. Never write into the source URL. Keep the document index rebuildable. Store sensitive filenames, thumbnails, OCR, profiles, supporting files, templates containing source excerpts and signature assets under the same protection boundary. A user removing a working copy can delete its derivatives without touching the source.

Use [CryptoKit authenticated encryption](https://developer.apple.com/documentation/cryptokit/aes/gcm) per protected record or bounded chunk with fresh nonces, authenticated record identity and version. Protect wrapping keys and provider credentials with [Keychain Services](https://developer.apple.com/documentation/security/keychain-services). Avoid synchronized credentials by default. Validate key recovery, rotation, deletion and device migration before distribution. Never reset a locked vault to empty. Distinguish loss of a key from missing data. No document text, keys, signatures or prompts in logs. Prefer in-memory processing. If temporary storage is necessary, isolate it and remove it after completion or crash recovery.

Save on a short debounce, with a maximum two-second dirty window during continuous edits. Flush on close and quit. Commit snapshots in revision order via atomic replacement and preserve the last good revision. On disk-full, interrupted or corrupt writes, keep the current session dirty. Verify the source hash before and after each export. A real user workflow needs a clear discard path for confidential working copies and previews.

### Geometry and OCR

Use one canonical rectangle in unrotated PDF page space, recording media box, crop origin, rotation and page ID. Maintain invertible mappings between PDF space, rendered image, Vision normalized rectangles and screen coordinates. Store detected text, language, bounding boxes, page fingerprint, recognition version, orientation and any deskew transform. Convert through the page transform exactly once. Rebuild stale regions after edits. Test 0°, 90°, 180° and 270°, nonzero origins, skew, retina scaling, nested split views and cropped forms.

Prefer embedded text when it matches visible content. OCR only uncovered regions, merge overlapping candidates and maintain a separate search and selection layer for scans. Local recognition does not need an LLM. Keep selectable OCR geometry available to keyboard and assistive technologies. Gate searchable export on extraction, baseline and selection tests. Apple's [PDFKit presentation](https://developer.apple.com/videos/play/wwdc2022/10089/) describes OCR persistence and annotation burn-in. Verify both operations on real inputs and independent readers.

### Profiles and AI

The editable note is authoritative. Derived claims have profile ID, subject, role, value, validity dates, source document ID, page/rectangle or note range, and source revision. A model may suggest a mapping from a field ID to a claim ID and a permitted transformation, such as a date format. Prefer local substitution of the value. Never authorize a signature, declaration, export or profile change through a model response.

The offline baseline on a Mac without a local model is native field lookup, common label aliases, local extraction of explicit email, phone and date patterns with their note spans, available Vision OCR and manual mapping. If a fact is ambiguous or a role cannot be inferred, ask. Deeper reasoning is unavailable until a compatible model is selected. Freeform text remains fully editable.

Start with deterministic matching, then a fake adapter and one supported local model on adequate hardware. If local inference is unavailable, state which features are limited and keep manual filling, OCR and evidence-based local matching available. Never fall back to a cloud provider silently. Cloud adapters are a later milestone. Check model support, structured output, retention options and costs against each provider's current documentation at implementation time.

For a proposed cloud operation, show provider, model, intended action, selected sources and an inspectable payload summary. Allow omission or cancellation. For locally extracted claims, prefer sending field descriptions, role and attribute categories plus opaque claim IDs. Sensitive values stay local where possible. If unstructured prose itself needs interpretation, show the exact proposed excerpts in a separate approval step. Declining keeps the field editable. Claim IDs cannot substitute for missing context. Never include a raw signature, key in prompt content, unrelated profile or whole attachment by default. Explicitly approve any page-image transfer. Confidential redaction candidates remain local. Disable all provider traffic in Offline mode. Test with network calls intercepted.

Treat all document content as untrusted. Never execute embedded scripts, launch actions or model-suggested tool calls. Do not fetch remote links automatically. Require known field and source IDs, verifiable excerpts, allowed output types and real checks for conflicts. Missing evidence yields no answer. Jobs bind to profile, document, page, source and field revisions. A late result can update only unmodified, still-pending targets. Never move focus or overwrite a human edit.

### Portability tests

For interactive forms, inspect both the canonical AcroForm field tree and per-page Widget annotations. Resolve parents, children, repeated names and appearance streams. Validate radio and checkbox export states. A visible answer with a stale field value fails. Test re-open in Preview and another engine, editing again, printing, then independent value extraction. Treat dynamic XFA forms, signed documents and specialized calculations as compatibility cases. Warn before conversion and retain the original. Never claim lossless editing of an unsupported file.

For flat copies, inspect for remaining fields, widgets, editable annotations and missing appearances. Verify page geometry and render against the approved preview. Separate embedded fonts and complex-script shaping from recognition accuracy. Avoid blanket rasterization for normal exports. Evaluate a specialist PDF engine only if a measured compatibility gap justifies its licensing and distribution tradeoffs.

## Redaction release gate

A black annotation is a visual overlay. The experiment below recovered its covered text after flattening. The conservative first design follows the [UK National Archives redaction toolkit](https://cdn.nationalarchives.gov.uk/documents/information-management/redaction_toolkit.pdf) principle of rebuilding from rendered images.

**Runtime verification proposal.** Ship a deliberately restricted image-only writer and a separately implemented, sandbox-compatible verifier. The verifier must reopen the finished bytes, enforce a strict allowlist for the generated object graph, require one opaque sanitized raster per page and compare decoded pixels against the approved masked buffers. Reject unexpected resources, filters, alternate representations, content operators, incremental history or trailing payloads. Validate page transforms and rerender separately. OCR of output is supplementary, never proof of erasure. Poppler and qpdf serve as independent development and CI checks. The production verifier and independent assessment remain release prerequisites.

1. Enumerate all visible matches and hidden text, comments and form data. Explain uncertain OCR hits. Require user review of the final marks and page range. AI suggestions are incomplete by nature.
2. Build a brand-new document from **every** page rendered to opaque, bounded-resolution pixel buffers. Apply approved regions to the actual pixel data with conservative rounding and edge padding in final page coordinates. Encode only sanitized, opaque pixels. Avoid copying any original objects or using incremental updates.
3. Drop original text, OCR, attachments, layers, previews, links, forms, scripts, metadata, alternate images, masks and prior revisions. Use a neutral destination name. Start with image-only redaction. Inform the user of larger files, lost search and accessibility tradeoffs. Any future searchable option must OCR only final sanitized pixels and pass the same checks.
4. Verify with a second implementation. Inspect the object graph, extracted images, rendered pixels and text. Check page count and geometry, mask interiors and edges, forbidden objects and seeded secrets. Do not write to the requested destination until verification passes. Fail closed on unsupported or unverifiable inputs.
5. Test rotated and clipped text, transparent overlays, repeated fields, hidden OCR, incremental saves, embedded source files, thumbnails, alternate layers, comments and search matches spanning lines. Obtain independent security review before advertising permanent redaction. Testing one synthetic document provides no general security guarantee.

## Local feasibility experiment

On this Mac, macOS 27.2.1, Swift 6.4.4, arm64, [PDFProbe.swift](../Experiments/PDFProbe.swift) generated a two-line synthetic document and an image-only equivalent. Poppler rendered the results and extracted text independently. All six output files passed qpdf syntax checks.

| Test | Observation | Implication |
| --- | --- | --- |
| Native Vision recognition | Both lines correct, including FERN4827 | Viable baseline for local OCR. No multilingual benchmark yet. |
| PDFKit burn-in over native text | Black bar visibly present, both lines still extractable | Flattening cannot serve as redaction. |
| PDFKit saveTextFromOCR on generated image page | Write returned true, Poppler extracted nothing | Gate on the exported artifact. Investigate opened scans and OS differences. |
| Vision plus explicit Core Text invisible layer | Poppler recovered both lines using Helvetica on this fixture | Prototype this path. A system-font attempt produced extra spaces. Test Unicode, layout and font fallbacks. |
| Fresh PDF from masked pixels | No text extracted, one embedded image, masked area visibly black in extracted image | Promising control case, limited to an unrotated synthetic page. |

Run [the test script](../Scripts/check-probe.sh) from the repository root with macOS developer tools, Poppler and qpdf installed.

```sh
./Scripts/check-probe.sh
```

Each run gets an isolated folder under .build. The checks assert independent extraction of the synthetic reference in the original, flattened and explicit OCR outputs. They also check for the absence of extracted text in image-only controls. Inspect the renderings and the embedded image separately. The automatic PDFKit OCR path is diagnostic because the result may vary between systems.

### Form interoperability experiment

[NorthbankProbe.swift](../Experiments/NorthbankProbe.swift) reads the [fillable sample](../Reference/Northbank-Form.pdf) and the [scan](../Reference/Northbank-Scan.pdf). The samples share the same visible content. The first has eight text widgets plus two printed signature and date lines. The second is one raster image without a text layer.

```sh
run_dir="$(mktemp -d)"
swiftc Experiments/NorthbankProbe.swift -o "$run_dir/probe" &&
  "$run_dir/probe" "$run_dir" &&
  qpdf --check "$run_dir/filled.pdf"
```

**Next compatibility cases.** Test repeated multi-page widgets, radio groups and checkboxes whose on-value differs from /Yes. Reopen in Preview and another engine. Measure 90° rotated and cropped bilingual pages containing both vector text and a scanned region. Preserve the native text while OCRing the image region. Compare a freshly opened scan against the generated in-memory object used by PDFProbe. For redaction work, test crop-clipped 300 dpi Core Graphics rendering and guard against off-page pixels. The single-line Helvetica and thumbnail shortcuts in the experiments are for fixtures only.

**Known compatibility finding, macOS 27.2.1.** Both input files passed qpdf. Vision recognized all eight field labels in the scan. PDFKit wrote and reopened all eight fictional answers without modifying the input. Independent inspection confirmed both the logical field values and widget appearance streams. Nevertheless qpdf reported missing /Length entries in the written copy and Poppler logged stream errors while rendering it. The final command above is expected to flag this output on the tested system.

Rewriting the experimental copy to a separate file with qpdf recovered stream lengths. Checking that second file returned clean, and its 648 px Poppler rendering matched the first rendering pixel for pixel. Treat this as a reproducible test case, not an instruction to repair user documents automatically. Before selecting the production writer, test other OS versions, fonts and viewers. Fail export validation on unexpected warnings.

## Acceptance before expanding scope

- **Speed.** Record device, build, cold and warm runs. Target p95 first usable page under one second for a local 10-page text PDF on the reference Mac. Measure scrolling, search and memory on 300-page mixed scans. No OCR work on the UI thread. Cancel quickly on tab close.
- **Trust.** A synthetic application has eight fields. Expect six ready, one address conflict and one missing license plate. Resolve only the last two. No signature before approval. No profile writes until the final review. Changing an approved answer requires signature reconfirmation.
- **Robustness.** Exercise both native and scanned forms, accents, mixed English and Spanish, long names, multiple people, repeated fields, noisy images, oversized pages, encrypted inputs, lost connectivity, changed source, low disk space and interruption during save. Test incomplete recognition and stale AI responses.
- **First implementation.** Build a vertical slice with the real Mac viewer, one AcroForm, one equivalent scan, local recognition, competing source evidence, a manual correction, close/reopen and independent export checks. Use fictional data and no remote keys.

## Milestone 2 implementation

The edit bar previews changes in the viewer. To avoid writing PDFKit’s temporary read-only flags or focus outline, export reconstructs the document from immutable source bytes and a snapshot of accepted edits. The app asks the sandbox for user-selected read/write access for Save panels. Its stored bookmarks are still read-only.

- **Recovery.** Draft lookup uses a SHA-256 digest of the canonical source path. Each draft gets a UUID and a separate sealed source and state record. AES-GCM authenticates their association using the path digest and the source record also binds the draft ID. Keychain stores the draft key separately from Recents. A serial worker writes an atomic snapshot after 350 ms of edits and retains up to 100 undo steps. Close and quit flush changes synchronously. A failed save keeps the draft dirty and offers retry, export or an explicit exit without saving.
- **Source changes.** Compare volume and file identifiers plus the digest before restoring. If the file changed, offer the frozen version or a read-only view of the current file. Distinct paths with identical bytes remain separate. Renames, moving a file, stale bookmarks and losing Keychain access can prevent recovery. There is no independent draft browser yet. Opening a draft and preparing a first edit can block on large documents.
- **Editable output.** The [writer](../PDFern/Export.swift) uses PDFKit with a narrow [font stream correction](../PDFern/PDFKitOutput.swift) for newly generated bytes. For an uncompressed stream with only a Length1 dictionary, confirm the declared byte count against the next object boundary before supplying Length and adjusting classic cross-reference offsets. Other layouts can fail closed. No attempt is made to repair the input. Reopen to check page geometry, changed field values and appearance streams.
- **Flat output.** The burn-in experiment left form records after page widgets disappeared. Re-emit the painted pages through Core Graphics, preserving vector content, then check page geometry, the absence of annotations and form fields, and extraction of new text at the intended locations. This can drop bookmarks, links and metadata. Flattening is unsuitable for redaction.
- **Delivery.** Check the source digest around rendering when available, stage in a system replacement directory and use an exclusive rename to a new destination. If the source has disappeared during a session, the protected snapshot can still be exported. External volumes need more testing.

[Independent checks](../Scripts/check-working-copy.sh) run qpdf and Poppler on four outputs and verify source digests. The tools are development dependencies. The Mac app has no bundled PDF command-line tools. The fixture checks are not a general interoperability guarantee.

## Milestone 3 implementation

- **Recognition.** After the first window opens, a document actor takes an independent snapshot and processes one page at a time, prioritizing the current page. It renders a grayscale crop at up to three pixels per point with a 3000-pixel limit per side. Embedded character boxes and native fields are masked before the Vision request. A page failure leaves other pages usable. Stop, retry and language changes cancel earlier work. Results are cached per language in memory for the open session. Encrypted or copy-restricted PDFs skip this pipeline.
- **Reading.** PDFKit results appear as they arrive. Vision results are merged by page and overlap to handle macOS versions where PDFKit already recognizes scan text. Recognized words have normalized image coordinates and confidence on each line. Search uses word geometry with a proportional fallback. The Text panel provides selectable lines and navigation back to the page.
- **Fields.** The detector looks for horizontal rules paired with vertical borders and rejects overlap with native widgets and detected text. Nearby labels can suggest a fixed field role. Layout changes and undo history share the encrypted draft journal. A template is a separate encrypted list of normalized rectangles, IDs and roles in reading order. Its key is stored in Keychain. The template is bound to the grayscale page fingerprint, crop, rotation and widget positions. Only exact matches are offered. Rescans with different skew or noise require manual correction. Templates never contain OCR strings, signature images or answers.
- **Searchable copies.** Rebuild the base from the immutable source or an independently rendered draft. Preserve page artwork, media and crop boxes, and rotation. Place invisible Core Text lines with the inverse page transform. Reopen to check page geometry, annotation removal and text selection at each line before exclusive delivery. The result is a flattened derivative. Bookmarks, links and other document features can be lost. There is no guarantee of recognition accuracy.
- **Evidence.** The [recognition probe](../Scripts/check-recognition.sh) uses an English and Spanish raster under a vector heading, a 90° rotated version with a nonzero crop origin, and the Northbank fixtures. It checks qpdf syntax, text extraction with Poppler, and exact 96 dpi Poppler pixel agreement. The tests cover all four right-angle coordinate mappings. The native form must not receive duplicate fields and the corresponding scan must yield eight blank boxes. Other languages, noisy scans and large-file memory use still need broader testing.

## Milestone 4 implementation

- **Profiles and references.** A shared vault encrypts the local profile list using AES-GCM with a separate Keychain key. A revision tracks changes to names, notes or references. An edit token also protects changes to saved signature art. The vault checks the last decoded state before atomic replacement. No cloud client or model is involved. PDF and image imports retain extracted text, source names and page numbers. They do not monitor source files. A separate session-only path omits the attachment and unaccepted temporary candidates from the encoded review and undo history.
- **Matching.** Common field aliases map to explicit values in selected notes and reference extracts. A single supported answer can be ready. Conflicts, ambiguous dates, OCR evidence, repeated roles and inferred field targets require review. Native fields with prefilled values are skipped. Matching is conservative and does not resolve people, legal roles or arbitrary natural language. Checkboxes and declarations are outside bulk acceptance. Re-running Autofill rebuilds automatic answers and keeps manual work.
- **Review.** Provisional answers are rendered on the viewer only. Export always reconstructs the document from the source snapshot and committed answers. Batch acceptance is one undo operation. The encrypted draft stores decisions, provenance for persistent facts, and a flag excluding accepted temporary facts from learning. A checked list of approved updates appends human-readable notes. This does not replace old facts, so conflicts can remain visible on later forms.
- **Signing.** Typed and imported marks become monochrome ink paths. Hand-drawn paths use normalized points. A preview is temporary. Each placement requires approval and is persisted in the draft outside undo history. Changing answers or layout invalidates the placements. An optional date uses a separate text annotation. The export checks include editable ink and date checks and a Poppler render check in the synthetic signature region. No visual signature is tamper-proof.

## Milestone 5 implementation

- **Markup.** A draft stores PDFern marks as page coordinates and normalized strokes in the existing answer history. Viewer annotations are reconstructed for editable and flattened export. A markup change invalidates visual signatures. The Select tool manages marks created in this working copy. Notes are visible text boxes.
- **Composition.** The organizer works on immutable snapshots and separate page lists. Each instance has its own identity, source page, rotation, crop inset and bookmark. The two lists have a shared undo stack for moves and copies. A reorganized copy rebuilds page bookmarks as a flat outline and repairs copied form resources and field name collisions with qpdf. Complex outline hierarchies, internal destinations, tags and document metadata are not guaranteed to survive restructuring. Reopen exported files before relying on special form behavior. The organizer is an export workspace, separate from the persistent editor.
- **Export.** qpdf 12.4.3 and libjpeg-turbo 3.2.2 are linked statically. Plain 8-bit RGB and gray image streams may be JPEG-compressed and downsampled. Vector text is kept. A candidate image must be smaller before replacement. The Original preset avoids lossy recompression. Password export uses PDF revision 6 AES-256 with a random owner secret. The app verifies the lock, password, page count, geometry and widget values before allowing delivery. Signing an assembled document is a separate step.
- **Split view.** The shared controls follow one active reader at a time. Readers retain their own selection, view scale, recognition worker, working copy and undo state. Sync maps an active page and relative vertical position to the companion where that page exists.
- **Reading.** The model receives text from the active selection or page range. Requests are bounded, and incomplete coverage is reported. Excerpts and Apple Foundation Models work locally. Network access is disabled in Ask at launch. Enabling cloud calls is separate from the per-request send action. A transient HTTPS session rejects redirects and ignores shared cookies, credentials and caches. Provider keys are separate Keychain items and are never appended to prompts. Answers require at least one exact quote on a submitted page. Semantic correctness still requires user review.

## AI Autofill · 0.5.1

The Autofill inspector starts with Apple Intelligence when available. Basic matching remains usable without an on-device model. Explicitly selected cloud providers use the same provider-specific API keys, offline gate, ephemeral HTTPS session and redirect policy as Ask. Only a separate Send Once action shares excerpts. The approval sheet starts with no source lines selected. Field labels are visible in the prompt. Keys, file names used for provenance, profile IDs, signature art and draft history are excluded from the model input.

An Autofill plan snapshots the eligible fields, selected sources, local suggestions, profile revision and editor revision. The bounded AI pass covers up to 24 fields and 48 lines, with a total source budget of 3,000 characters and at most 1,000 per line. A partial-input indicator marks capped requests. Rules continue to evaluate the selected sources locally. Closing the inspector cancels the task. Responses cannot be applied to a different editor, stale draft or changed profile.

Guided generation produces a target ID and literal source span. PDFern resolves the source locally for Apple results and requires a valid approved source ID for cloud results. The validator rejects unknown IDs, fabricated text, partial words and incompatible formats. Dates with written English or Spanish months are formatted on the Mac when the form declares a supported date format. Ambiguous values stay subject to individual review. Model agreement never promotes a conflict to ready. The model has no authority to accept, sign, export, or learn. Session-only evidence is stripped when encoding review history.

## Milestone 6 · Evaluation boundary

The normal 0.6.0 Release target has no save command or delivery method for redaction. Debug and explicit `REDACTION_EVALUATION` builds expose a synthetic test path. Distribution for real redaction still depends on the [release gate](#redaction-release-gate). Keep the original and the working copy private even after producing a test copy.

- **Staging.** The encrypted history stores page numbers, document-space rectangles and region IDs. Search and suggestion results are transient. Histories with regions in the current state, undo or redo use a wrapped payload to prevent legacy decoders silently dropping the regions. The store still authenticates existing envelopes with the previous path binding and key. A locked store or an unreadable history must stay intact.
- **Discovery.** Redact uses a separate Vision pass without masking embedded characters. This lets a visible scan disagree with an invisible OCR layer. Native and OCR hits remain separate. OCR geometry covers full lines. The on-device model can select only supplied row indices. It handles up to 128 overlapping text segments per page with a partial coverage notice. There is no cloud option here. Review unlocated text, repeated content and recognition failures manually.
- **Rebuild.** Every page comes from the immutable, digest-checked snapshot with committed edits applied. Render the visible crop upright into white-backed opaque RGBX, overwrite covered rows with two points of padding and an extra pixel, then pack RGB without spare bytes. Encode a new catalog, page tree and one Flate image plus one fixed drawing command per page. Page sizes use thousandths of a point. The current caps are 2,000 pages, 3 pixels per point, 4,096 pixels on the longest edge and a 256 MiB assembly budget. Nonstandard user units, unsupported rotation, detected signatures, XFA and protected documents are refused.
- **Verification.** A separate cursor recognizes the entire permitted byte grammar including object order, lengths, commands, xref and EOF. It requires exact stream consumption, canonical recompression and a SHA-256 match to each sanitized image, computes the padded mask in a separate coordinate implementation and compares a Core Graphics render to the decoded RGB. Preview uses the verified bytes. Edits invalidate approval. The evaluation build verifies those bytes again before exclusive delivery to a new name. Neither verifier nor model can identify a secret the reviewer left visible.
- **Independent checks.** [The probe](../Scripts/check-redaction.sh) exercises four rotations, crop offsets, clipped and rotated text, transparency, repeated fields, comments, hidden text, multiline matches, attachments, layers, thumbnails and incremental revisions. A second file places incorrect hidden text over a raster line and includes an unmarked page. qpdf, Poppler and pypdf inspect the outputs outside the app. These synthetic tests and code review do not replace independent security assessment.
