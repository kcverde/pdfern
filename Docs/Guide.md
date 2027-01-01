# PDFern guide

[Back to PDFern](../README.md)

## Reading and editing

Open a local PDF from Finder, drop it on a PDFern window or press ⌘O. Browse thumbnails with ⌘1, jump to a page, change the page layout, select text and search with ⌘F. Use ⌘G and ⇧⌘G to cycle through matches. Choose **File → Show Recents** (⌘R) to reopen a recent document. In a multipage PDF, click the page count, type a page number and press Return to jump there. Choose a zoom level from the percentage menu or change the page layout in **View → Page Layout**.

Choose **View → Customize Toolbar…** to add, remove or rearrange tools. In a narrow window, use the chevron in the panel header to collapse the panel and see more of the document. Click the chevron at the window edge to pick up where you left off.

Click a supported field or choose **Fill**, then type directly on the page. **Add Text** places text on a static page or scan. Press ⌘2 to inspect recognized text, adjust inferred fields or reuse a blank template. Recognition uses Apple Vision on this Mac. Autofill uses Apple Intelligence on supported Macs, checks suggestions against your selected sources and shows the evidence for review. The [interactive prototype](../Reference/PDFern.html) illustrates the future form workflow with fictional data and simulated suggestions.

To place text or a new scan field with the keyboard, choose **Add Text** or **Add Field**. Use arrow keys to move the outline one point at a time, or hold Shift for ten points. Press Return to place it or Escape to cancel. In Markup, choose **Place with Keyboard** for text, notes, lines, arrows and shapes. A signature always requires **Apply to Page**.

### Try the document tools

| Shortcut | What to try |
| --- | --- |
| ⌘3 · Markup | Right-click selected text for **Highlight**, **Underline** or **Strikethrough**. Open Markup to change color or style. Drag for pen, arrows, lines and shapes. Click to place a note or text. Select a PDFern mark to move, resize, recolor or delete it. |
| ⌘4 · Organize & Export | Add PDFs or images. Drag thumbnails or use Earlier and Later. Rotate, duplicate, delete, crop, insert a blank page or add a bookmark. Use a range like `1, 3-5` to extract pages. Copy or move pages between A and B to split or combine files. |
| ⌘5 · Ask PDF | Search for local excerpts, or choose Apple Intelligence on supported Macs. Ask about a single-page selection or chosen pages. Click a source to return to its page. |
| ⇧⌘F · Fill Form | Open the field editor. Use Tab and Shift-Tab to move between fields. |
| ⌘7 · Autofill | Check detected fields, pick a profile and review suggested answers. |
| ⇧⌘R · Review Answers | Jump between unresolved answers with ⌃⌘↑ and ⌃⌘↓. |
| ⌘S · Save Draft | Save changes to the encrypted draft on this Mac. Autosave stays on and the original PDF stays unchanged. |
| ⇧⌘S · Save PDF Copy | Save a separate PDF, even before making edits. Choose a format, quality and optional password. |
| ⇧⌘E · Export Images | Save all pages or a range as PNG or JPEG files in a new folder. |
| ⌘P · Print | Choose **File → Print…** or click the printer icon to select a printer and page range. In split view, click the PDF you want to print first. |
| ⌥⌘S · Sign | Prepare a signature for explicit approval. |
| ⌘6 · Open Beside | Choose another PDF. Click a pane or its title to target it. Zoom independently, enable Sync scroll, or separate the windows again. |

Markup is part of the encrypted working copy. The page organizer is a temporary workspace. Save each assembled PDF before closing it. The original and the existing draft are unchanged. To start from images alone, choose **Create PDF from Images or Files** in Recents. Crops and markup never securely erase content.

If an edited form has blank required fields, **Organize & Export** and **Add Other Pane** ask whether to continue with a draft. Pages from that form carry the draft warning through page transfers and add **DRAFT** to the suggested output name. You can still organize untouched blank forms without a warning.

For PDF output, choose Original, Balanced or Smaller. In the organizer, **Prepare Preview** builds the file, checks it, and shows its actual size. PNG and JPEG outputs are unencrypted. Use a new destination for every copy.

### Save a PDF without its opening password

After unlocking a supported PDF with full permissions, choose **File → Save PDF Copy…** (⇧⌘S). Re-enter the current password, uncheck **Require password to open the copy**, and choose **Choose Location…**. Save under a new name. The original stays encrypted and read-only. PDFern doesn’t store the password. To protect the copy, leave the box checked and enter and confirm a new password. Recognition and editing remain unavailable on the encrypted original.

### Redact · synthetic evaluation only

**Do not use this feature to release sensitive material.** The [independent security assessment](Redaction-assessment.md) is pending. The standard build supports staging and preview. To exercise the save step locally, run `./Scripts/build-reader.sh --evaluate-redaction` and open the evaluation DMG it prints. Both builds use the same local working copies.

1. Open a fictional PDF and choose **Tools → Redact (Experimental)…**. Select text and choose **Mark Selected Text**, draw a box, or press ⌘K in the panel to add one. Select a region in the list to move or resize it with the keyboard. Adding a region revokes any signature approval.
2. **Find All** checks embedded text, annotations, field values and a fresh OCR pass over the visible pages. Check results individually with **Show**, **Mark** and **Skip**. The same text can appear twice. OCR marks entire lines. On supported Macs, **Suggest on This Page** uses Apple Intelligence locally. Both methods can miss sensitive content.
3. **Preview All Pages** shows the rebuilt, image-only PDF. Check the visible content and edges of every mark. Tick each reviewed page before choosing **Approve & Save Test Copy** in the evaluation build. Use a new destination. Image-only files can grow and lose selectable text, forms, search and screen reader access to the text.
4. Red outlines are pending marks. The original and encrypted working copy retain the underlying text. Ordinary export, printing and Ask are paused while marks remain. Remove the marks or discard the working copy to resume ordinary exports of the unredacted document. Older versions cannot open histories containing redaction marks.

### Optional AI reading

Ask starts offline. **Find excerpts** works without a model. Apple Intelligence requires macOS 26 or newer and an available on-device model. The generative options support questions, summaries, explanations, translations and extraction of dates, amounts and obligations. The app checks returned page numbers and quotes against the submitted excerpts. Read the citations before relying on an answer. Exact quotes alone cannot establish that an interpretation is correct.

For OpenAI, Gemini or Anthropic, explicitly enable cloud requests, enter a supported model ID and provide your own API key. Saving a key in Keychain is optional. Review the actual text and instructions before each **Send Once**. Provider charges and data policies apply. No PDF attachments, images, profile records or other panes are added to the request. Text in the selected document may itself be sensitive. Cancel or narrow the scope to exclude it.

### Try Autofill

Choose **Autofill** in the toolbar or press **⌘7**. The separate **Review** button reopens existing suggestions. Select the profile and check **Match with**. Apple Intelligence is the default when available. Choose **Basic matching** for offline rules alone. A saved review is never silently recomputed after an update.

The field count excludes prefilled native values, recognized signature or consent fields and separate offers for today’s date. Choose **Add or Adjust Fields** to correct the current page. On long documents you can run a first pass before recognition finishes. A partial review covers only fields available at that point. Run Autofill again after scanning finishes to include the rest.

For generically named fields, PDFern can recognize a printed caption above or to the left. Those matches need individual review. Two-part names and state/ZIP combinations can supply separate answers when individual values are missing. Check the order before confirming.

PDFern reads date formats from the printed form, field hints and scanned labels. It accepts English and Spanish month names. Written month masks use English for YYYY and Spanish for AAAA. For a date that could mean either day/month or month/day, select the correct interpretation in Review. **Use today’s date** appears for recognized blank application or signing dates, including the line beside the signature on the Northbank samples. It uses the Mac’s current date only when clicked and never applies a signature.

For a quick test, paste “Maya Chen born April 18 1991” and “I live on Garden Lane 8, 456, 12345 Sampleton” on separate lines in a fictional profile. On the Northbank form, check the date format, apartment and city. A postal code alone cannot establish a US state. Review the partial value before using it. Missing contact and plate details should remain blank.

1. Open a fresh copy of the [fictional Northbank form](../Reference/Northbank-Form.pdf). Click **Autofill → New Profile**. Name the profile Maya and paste these fictional notes.

   > I’m Maya Chen, born 03/18/1991. My email is maya@example.org and my phone number is (503) 555-0142.
   >
   > I live at 42 Cedar Lane, Portland, OR 97205.

2. Save the profile. Expand **Supporting documents and notes**. For a second address, enter “Street address: 18 Alder Road” in the one-off facts box. You can also add a reference PDF or image. Choose **Basic matching** to reproduce the rule-based example and click **Suggest Answers**.
3. Two answers need your attention, and six suggestions are ready to accept. Choose an address, enter a fictional license plate and accept the ready answers. Expand **Resolved** to revisit confirmed answers and fields left blank. Only confirmed suggestions are included in exported copies. An unfinished draft export prompts for confirmation.
4. **Review Profile Updates** lets you append only the facts you check. If you edit an answer, use Undo or Redo, or change the profile, review and select the facts again. Session-only sources are excluded from profile learning. Accepted values remain part of the document.
5. The signature button also works without Autofill. Type a name, draw or import dark ink on a light background. Preview the mark, click to place it or move it with the arrow keys, adjust its width and optionally include today’s date. Press **Apply to Page** for each placement. Saving a reusable mark to a profile is opt-in. These are visual marks, not certificate signatures.

**Reposition** previews a move. Cancel or press Escape to keep the approved signature and date at their original location. Editing the document revokes signature approval, even if you later cancel typing or use Undo.

Profiles are encrypted with a local Keychain key. Attaching a reference stores its extracted text and page numbers, not the original file. Reattach a file to refresh it. References support unencrypted, copyable PDFs of up to 50 pages or common image formats, up to 30 MB each. Drafts have their own encrypted history. Deleting a profile does not erase existing drafts or exported documents.

AI-only suggestions require individual confirmation. A sparkle identifies matches the model found in the selected text. Rules also run locally, and a model agreeing with a ready rule-based answer does not change its status. A dashed underline marks each provisional answer on the page. A matching excerpt proves the text is present, but you still need to check the person, field and date. Scanned suggestions always need individual confirmation.

For optional cloud Autofill, enable cloud requests, choose OpenAI, Gemini or Anthropic, and enter a model ID and your own API key or use a key saved in Ask. **Review Request** starts with no source lines checked. Select only the lines to share and inspect the field labels, instructions and source text before **Send Once**. Provider charges and data policies apply. The model sees no PDF files or saved signatures. Unchecked lines can still supply local rule-based answers. Turning on cloud access does not change the default Autofill provider.

### Try a working copy

**Draft saved** means PDFern can restore your work on this Mac. To create a file you can share, choose **Save PDF Copy…**.

1. Open [the interactive form](../Reference/Northbank-Form.pdf). Click Full name and type a fictional answer directly in the field. Press Return to finish or Escape to cancel.
2. Choose **Add Text**, click a blank area and enter some text. Click the text again to change or remove it. Try the Undo and Redo arrows.
3. Close and reopen the same PDF. The answers and undo history should return. To remove the draft and its undo history, choose **Discard Draft…** from the ellipsis menu. Clearing Recents leaves saved work intact.
4. Choose **Save PDF Copy…** and pick a new filename. Editable PDF keeps compatible fields and text annotations. Flattened PDF paints them into the pages. Flattening does not redact sensitive content.

If PDFern closes unexpectedly while you’re editing an Autofill answer, the working copy may reopen with unfinished text. It stays out of exports and redaction previews. Check the answer in **Review**, or select it in **Fill** and press Return or **Apply** to confirm it. Printing is paused until you resolve unfinished edits.

If another copy of PDFern saves or discards the same draft, **Save conflict** means your local edits are still in this window. Review them before closing. A separate PDF made here may lack newer edits or redactions. To load the latest version, choose **Close Without Saving** and reopen the original. Avoid editing the same draft in older versions of PDFern, which can still overwrite newer work.

### Try a scanned form

1. Open [the image-only scan](../Reference/Northbank-Scan.pdf). Press ⌘F and search for “License plate”. Results include recognized text as pages finish processing.
2. Press ⌘2 or choose **View → Recognized Text and Fields**. In **Text**, select and copy a line or use the target icon to locate it on the page. Automatic language detection can be overridden with English or Spanish.
3. Switch to **Fields**. Click a box to fill it. Drag its left edge to move it or its right edge to resize. Expand **Adjust Field** under the selected field to change its role, position, size or reading order, or to remove it. Choose **Add Field** to place a new box.
4. Choose **Save Blank Template**. Open a second copy of the same blank scan, press ⌘2 and select **Fields → Preview Template**. Check the orange outlines and choose **Apply Template**. Only matching page layouts are eligible. No answers travel with the template.
5. Choose **Save PDF Copy… → Searchable PDF** when recognition finishes. If pages are still pending, press ⌘2 to finish recognition and choose **Save Searchable PDF…** from the panel. This creates a separate, flattened copy with a selectable text layer. Review recognized text for mistakes. This is not a redaction tool.

Changing a scanned field’s role or moving it under a different caption clears its old suggestions and automatic answer. Run Autofill again to get fresh suggestions. If you entered an answer manually, clear it before changing the field’s meaning.

Removing a scanned field also removes its accepted Autofill answer. Applying a template does the same for the fields it replaces. Confirm or clear unfinished edits first. Confirmed manual text stays on the page. Undo restores the previous layout and answers together.

If you removed fields in an older version, check the page before reusing the draft for another person. Earlier versions could leave answers behind as ordinary text. Click any unwanted text in **Fill** and choose **Remove**.

During ordinary reading, PDFern recognizes the current page and reuses results as you navigate. Searching, opening Recognized Text and Fields, using Autofill or Review, or asking about other pages starts recognition across the document. Use **Stop** in the recognition panel to pause it and **Retry** to resume.

Recognition results stay in memory while the document is open. Templates are encrypted locally and match the rendered blank page. A different scan or a changed revision can require a new layout. Detection targets rectangular single-line boxes. Use **Add Field** for missed locations.

## Editing limits and Recents

This version edits ordinary, printable single-line text fields and adds single-line text annotations on unrotated pages. Encrypted files, detected signatures, XFA and rotated documents are excluded from editing. Other form controls and existing annotations are outside the editor’s scope. Export can refuse a file if its structure or content cannot be verified. Keep the original in place. Moving or renaming it can prevent automatic draft lookup.

Recents stores up to 20 read-only security-scoped bookmarks in an encrypted file under the app’s Application Support folder. The key stays in the Mac keychain. A differently signed build may require renewed Keychain access. Page previews are generated in memory and skipped for encrypted files. If a bookmark is stale, locate the source again with Open PDF.

See the [product roadmap](Product.md), [design brief](../Design/Style.md), [engineering evidence](Engineering.md) and [review decisions](Review.md).

## Build and install

Use full Xcode with the macOS 26 SDK or newer. The deployment target is macOS 14. Install CMake 3.31 or use `uv` for the project-local CMake fallback. The test and build scripts prepare checksum-pinned qpdf and libjpeg-turbo for both Mac architectures in `.build/` on first use. If you start in [Xcode](../PDFern.xcodeproj), run `./Scripts/prepare-pdf-tools.sh` first. The packaged app needs no Homebrew libraries.

```sh
./Scripts/build-reader.sh
./Scripts/check-installers.sh --standard
```

Open the DMG path printed by the build. Quit PDFern before dragging the new copy into Applications. Local builds do not check for software updates. The separate [distribution workflow](Distribution.md) prepares signed updates and notarization. The disk image and ZIP in `release/` are local ad-hoc builds without Developer ID notarization. The checked-in project is generated from [project.yml](../project.yml). Run `xcodegen generate` after changing the target definitions or adding source files.

## Running tests

Run these from the repository root.

| When | Command | Coverage |
| --- | --- | --- |
| Working on one area | `./Scripts/test.sh ProfileTests` | One complete test class. Use the filename from [PDFernTests](../PDFernTests/) without `.swift`. |
| Checking everyday changes | `./Scripts/test.sh` | Skips reader benchmarks, screenshot text recognition and live Apple Intelligence tests. Document OCR and keyboard checks still run. |
| Before a release | `./Scripts/test.sh full` | The full Xcode suite. Live model tests skip if Apple Intelligence is unavailable. |

Xcode’s Test action still runs the full suite. For releases, also run the independent export checks below.

## Checking exports

Run `./Scripts/check-redaction.sh` with qpdf, Poppler and a Python environment containing pypdf, ReportLab and Pillow. Set `PYTHON` to that environment’s Python executable. The probe makes its own fictional documents and checks independent extraction, rendering, pixel boundaries, object structure and OCR disagreement.

Run `./Scripts/check-tools.sh` to check page assembly, form independence, AES-256 output, image conversion and markup. The app includes [third-party notices](../Native/Notices.txt). This software is based in part on the work of the Independent JPEG Group.

Run `./Scripts/check-recognition.sh` to check bilingual extraction, scanned form detection and pixel comparisons, including a rotated and cropped page. Run `./Scripts/check-working-copy.sh` with Xcode, Python 3, qpdf and Poppler installed. It exercises both export types against both fictional fixtures and leaves the results and renderings under `.build/`.

## Prototype and experiments

Open the design reference in your browser from the repository root.

```sh
open Reference/PDFern.html
```

With macOS developer tools, Poppler and qpdf installed, run the [synthetic PDF checks](../Scripts/check-probe.sh). Each run uses a fresh directory under the ignored .build folder.

```sh
./Scripts/check-probe.sh
```

The [form interoperability experiment](Engineering.md#form-interoperability-experiment) is a separate diagnostic. It deliberately exposes a PDFKit output compatibility issue observed on macOS 27.2.1. Successful reopening alone is insufficient for release.

## Development boundaries

Protect originals. Use only synthetic documents in development and tests. Keep personal profiles, keys, signatures and real documents out of source control. The app must remain useful offline. Never silently send source data to a provider, apply a signature or change a profile. Flattening annotations cannot safely remove sensitive information.
