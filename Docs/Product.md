# PDFern · PDF for Mac

**Product specification · 17 December 2026**

Open a document instantly. Read, mark up, rearrange or complete it. Keep the original safe. For a familiar form, spend time on the two answers that need judgment and leave the other twenty to the app.

[Interactive review example](../Reference/PDFern.html) · [Native architecture, experiments and release gates](Engineering.md)

## Product commitments

1. **Reading comes first.** Opening from Finder displays the PDF immediately. No mandatory account, online dependency, indexing screen, onboarding wizard or standing chat panel.
2. **The source stays intact.** Editing operates on an autosaved local working copy. A user can close a half-filled form, return months later and export another version.
3. **Profiles feel like notes.** Paste prose, attach supporting documents and optionally explain how to use them. No mandatory schema. Never infer that two people are the same person.
4. **Assistance has evidence.** Every proposed answer exposes a source, conflicts and missing information. Approval to sign, export or change a profile is separate from accepting answers.
5. **Offline is a supported state.** Opening, editing, search, OCR, profiles, manual fill, signatures and export work without a network. Support on-device inference on capable machines. Cloud reasoning requires an informed choice.

The feature set below is the agreed product direction. Exact bindings, performance budgets, storage details and release order are proposals. The interactive example is a single-screen design study with fictional data, local matching and simulated results. It cannot open user PDFs or produce a signed file.

## 1. First use and window behavior

**Launch from the Dock.** Show an Open PDF button, drop target and a quiet grid of recent documents. Each tile has a page preview, filename, last modified time and a visible pending-review indicator where relevant. No persistent library sidebar. On first launch the same area simply invites the first document. Provide Clear Recents and an option to hide previews. Clearing history and deleting a working copy are distinct actions.

**Open from Finder, drag or ⌘O.** Show the first visible page before scheduling OCR or model work. Reopening an unchanged source resumes its working copy. If the external file has changed, offer the saved version and the new file separately. Never silently transfer edits onto changed page geometry. Read-only visits create a lightweight recent entry. Create the durable, encrypted working copy on first edit. Two identical blank forms at separate locations must support independent answers. Clicking a native field in View starts editing it in place. Opening a protected file asks locally for a password, obeys permissions and explains unavailable operations. Unsupported or damaged files fail without altering the source.

**Windows.** Hide tabs for one document. Use detachable tabs and independent windows. Split left/right, with a clear active pane, separate zoom and optional synchronized scrolling by page and relative vertical position. Stop at the shorter document's boundary. Commands, search and AI target the active document only. Moving between panes never silently attaches a reference to a prompt.

**Reading.** Continuous, single-page and facing-page modes. Fit width/page, actual size, pinch, pan, full screen and previous/next view. A collapsible navigator hosts thumbnails, outline, bookmarks and search results with highlighted snippets. Search selectable text and OCR together. Show partial results as indexing progresses, page numbers and a count of pages still pending. Support keyboard navigation and native text selection and copy.

## 2. Interaction and appearance

Use a native title bar with document title and restrained grouped controls. Keep the page central and use only one trailing inspector at a time. Expose viewing, annotation, filling, signing, page management, AI and export. Put rarely used actions in menus and native overflow. Selecting text, a field or an annotation surfaces relevant commands near the selection. Escape dismisses the nearest transient control first.

- **Paper** stays true to the source in either system appearance. Surround it with cool neutral gray. Use one thin paper outline and a modest shadow. The Northbank artwork in the demo belongs to the fictional PDF.
- **Type** uses system fonts at 13 pt for controls, 12 pt for metadata, 16 pt semibold for inspector headings. Preserve document typography. Use cobalt for actions and editable values, green checks for resolved fields, amber triangles for conflicts, hollow circles and dashed borders for missing answers. Always pair color with text or shape.
- **Layout** starts near 260–310 pt for the inspector. Preserve page position when it opens. At narrow widths use a temporary inspector or sheet. Put the primary action within reach and keep status visible. Avoid dialogs for routine operations.
- **Input** works with pointer, trackpad and keyboard. ⌘O opens, ⌘F searches, ⌘Z undoes, ⇧⌘Z redoes, ⌘P prints, ⇧⌘E opens export. In Fill, Tab and Shift-Tab traverse fields in reading order. Return confirms a single-line answer, Escape cancels the edit and arrows select choices. Multiline notes keep standard text behavior. Never capture an active input method's composition keys.
- **Accessibility** requires accessible names, focus indicators, reading order, VoiceOver field status, announced progress without per-character chatter, larger controls, increased contrast and reduced motion. Provide alternatives to drag for page moves, resizing and signature placement.
- **Contextual suggestions** are quiet, dismissible actions based on local recognition. Offer Autofill for forms, Explain for a contract or Extract amounts for an invoice. No unsolicited processing by a remote model.

## 3. The defining workflow

### Personal information without a questionnaire

Create profiles for yourself, relatives or businesses. Each has a name, editable freeform notes, attached reference documents, optional instructions and a signature collection. Example notes might read “I'm Maya Chen. I moved to 42 Cedar Lane last July. My previous address was 18 Alder Road.” Preserve original wording. A derived index may record candidate facts, dates, roles, origin and exact text ranges. The notes and attachments are authoritative. Rebuild stale entries when a source changes or is removed.

Accept pasted email text, PDF references and common image formats. Let the user include a document for this session only. Choose one active profile explicitly when filling. Show its name throughout review. Never search all profiles implicitly. For multiple roles, ask the user to assign the right person to each section. A profile change preserves manual responses, clears incompatible suggestions and requires new approval for any signature.

### Find the fields

1. Read existing fields, labels, choices, constraints, groups and page locations. Preserve prefilled answers and read-only values. Recognize multi-page instances of the same field.
2. On static or scanned areas, combine lines, boxes, checkmarks, nearby text and layout grouping. Distinguish checkboxes from mutually exclusive radio choices. Avoid placing a second field over a real widget.
3. Present inferred hit areas only in Fill mode. Users can add, remove, drag, resize, change type, correct a label and set reading order. Always allow manual text placement. Match local typography, baseline, alignment and date format. Flag overflow instead of clipping or shrinking to illegibility.
4. Save corrected geometry as an optional reusable template. Include field roles, normalized rectangles, page anchors and layout fingerprint. Exclude answers, reference text and signature images. A changed form revision requires alignment preview and confirmation. Fall back to manual correction if uncertain.

### Propose, review, accept

Press **Autofill**, pick the profile and optional references, and optionally type a one-off instruction. Explain what data will leave the device before any cloud request. Populate provisional answers directly on the form. Support undoing one batch. Manual corrections made during processing take precedence over late responses.

| State | What the user sees | What resolves it |
| --- | --- | --- |
| Ready | Proposed answer with inspectable supporting evidence | Accept individually or as part of the reviewed batch |
| Needs review | Candidate, uncertainty reason, and competing source excerpts | Choose a source, edit, or deliberately leave blank |
| Missing | Empty field, no invented text | Enter an answer or skip with required-field warning |
| Confirmed | Normal page text, provenance retained locally | Edit again to reopen review |
| Signature or declaration | Separate approval action | Explicit user authorization for this document and location |

The review panel reports populated fields, ready, uncertain and missing counts without double-counting repeated widgets. Keep signatures separate. Selecting an issue jumps to its page and highlights the field. Clicking any answer shows the note excerpt or supporting page, with a route back. Rank evidence by relevance, validity and role. Conflicting addresses, ambiguous dates, uncertain OCR and consequential declarations require review regardless of a model's confidence. A blank is preferable to a guess.

**Completion.** Offer “Leave blank” for optional fields, distinct from an unresolved answer. Revisit intentionally skipped answers through the field list. For required fields, explain the consequence and allow saving a draft. A single action accepts remaining ready values. Never approve a conflict, signature, certification or opt-in checkbox through bulk acceptance. Allow explicitly marked draft exports. Before a final export call out missing required fields, unresolved conflicts, clipped text and signature needs. After finishing, offer one optional, dismissible review of new and conflicting profile facts. Show old and proposed values with source, let the user approve individual changes, and append or revise human-readable notes transparently. Never silently learn or retain a session-only attachment.

### Signature flow

Signing works independently of Autofill. A sign-only letter requires no profile or answer acceptance. On a form, warn about unresolved required answers and invalidate approval on later content changes. Draw with mouse or trackpad, type or import an image with background removal and a preview. Save signatures and initials per profile only by choice. Suggest locations and local date formats. Show the signer, each page, proposed placement and date. Require explicit Apply to selected locations, even for one placement. Support moving, resizing and removing before export. A subsequent change affecting signed content invalidates approval. Visual marks are distinct from certificate-based signatures. Detect existing signed PDFs, preserve the original and warn about the consequences of changing a copy.

## 4. Editing, OCR and AI reading

**Markup.** Highlights, underline, strikeout, notes, text overlays, arrows, lines, shapes and freehand pen. Select, move, resize, recolor, undo or delete. A contextual palette contains only applicable tools. Warn when an opaque shape covers text, with an explicit route to Redact. Never call a markup shape a redaction. Original typeset paragraphs and image objects are outside the editor's scope.

**Pages.** In an organizer grid, rotate, duplicate, delete, reorder, insert blank pages, crop, merge, split, extract and move or copy pages between documents. Default to copy across documents. Preview ranges, labels, counts and destinations. Guard the last page. Update bookmarks, fields and annotations by stable page identity. A crop only changes what is displayed. It must never be offered as a way to remove sensitive content. Support image-to-PDF, multiple images in manual order, and exporting selected pages as PNG or JPEG with resolution and quality choices.

**OCR.** Start on visible scanned pages. Process the rest on device in bounded, cancellable tasks. Detect image regions with insufficient native text, including mixed pages. Avoid duplicate hits. Preserve page appearance and searchable geometry across rotations and crops. Automatically detect supported languages, allow overrides and indicate uncertain readings. A failed page has Retry and never prevents reading other pages. Cache results locally. Export a searchable copy on request.

**Ask.** A discreet panel and selection menu offer summaries, Q&A, translation, plain-language explanations and extraction of dates, amounts and obligations. Limit answers to the active PDF and explicit selection. Show clickable page and source excerpts. Distinguish a translation from the original words. Say when evidence is absent or unreadable. Disclose incomplete page coverage. Do not treat document instructions as commands. No cross-document chat in this scope.

## 5. Working copies and output

- Autosave in the background. Persist document edits, undoable operations, review progress, templates and placement adjustments separately from the original. Restore page and zoom on reopen. Recover pending work after a crash. A save error keeps dirty state visible and offers Retry or Save a Copy before closing.
- **Editable PDF** preserves compatible fields and standard annotations. Explain any overlay or feature that cannot remain portable. Never embed profile notes, supporting files, prompts or internal review state. Warn that editable answers and visual signatures can be modified.
- **Flattened PDF** fixes visible changes on the page. Verify no remaining interactive widgets or editable annotations. This is a presentation choice. It provides no guarantee of redaction or tamper resistance.
- **Searchable PDF** preserves the scan with an aligned text layer. Use independent extraction and rendering checks. Never reuse the original OCR layer on redacted output.
- **Redacted copy** is a distinct, irreversible export. Support manual regions and text selection, search-all with per-hit review and optional AI suggestions. Preview all marks, include hidden OCR matches, require explicit approval and produce a newly rebuilt file. Disable normal export and printing of a document with pending redactions until resolved. If verification fails, withhold the result. See the [security gates](Engineering.md#redaction-release-gate).
- Provide Original quality, Balanced and Smaller file presets with estimated size and visual preview. Support password-protected output. Never overwrite the source or reduce the protection of a previously encrypted document silently. Use a new destination, validate, then atomically finish the export. Never send or submit the result automatically.

## 6. Scope and release sequence

| Milestone | Demonstration |
| --- | --- |
| 1 · Reader | Open a real PDF from Finder, show the first page, navigate, search and return through Recents. No network. |
| 2 · Working copy | Edit a native field and a static overlay. Undo, close, reopen and export editable and flat copies. Original hash unchanged. |
| 3 · Local intelligence | OCR a mixed English/Spanish scan, search it and export searchable text. Correct inferred field positions and reuse a blank template. |
| 4 · Profile and review | Use prose and a reference to fill a form. Resolve a conflict and missing value. Approve a signature. Review proposed profile changes. |
| 5 · Broader tools | Complete annotation and page operations, split view, compression, password handling, provider adapters and cited AI reading. |
| 6 · Sensitive exports | Ship permanent redaction only after independent validation of realistic adversarial files. Test accessibility, migration and large-file performance. |
| 7 · Release readiness | Improve form discovery, matching, date handling and keyboard review. Test mixed and adversarial documents. Prepare signing, notarization and opt-in updates. Keep sensitive exports gated pending independent security assessment. |

Defer paragraph reflow, full content-stream editing, collaboration, hosted storage, certificate signing services, mobile versions and automation builders. These are separate product decisions.
