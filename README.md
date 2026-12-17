<p align="center"><img src="Design/PDFern.png" width="100" alt="PDFern folded page and fern"></p>

# PDFern

A native, offline PDF reader and form editor for Mac. Fill in a document, close it mid-edit and come back later. Export a separate copy while keeping the original intact.

**Milestone 2 · Working copies** — Open a local PDF from Finder, drop it on a PDFern window or press ⌘O. Browse thumbnails with ⌘1, jump to a page, change the page layout, select text and search with ⌘F. Use ⌘G and ⇧⌘G to cycle through matches. Press ⌘R for Recents.

Click a supported field or choose **Fill**, then type in the edit bar. **Add Text** places text on a static page or scan. PDFKit can recognize some scanned text on supported Macs. Dedicated OCR and profile assistance are later milestones. The [interactive prototype](Reference/PDFern.html) illustrates the future form workflow with fictional data and simulated suggestions.

## Build and install

Open [PDFern.xcodeproj](PDFern.xcodeproj) in Xcode and run the PDFern scheme, or use these commands from the repository root with full Xcode selected. The project targets macOS 14 or newer and uses the Swift 6.2 or newer compiler. No external runtime packages or API keys are needed.

```sh
xcodebuild -project PDFern.xcodeproj -scheme PDFern -destination 'platform=macOS' -derivedDataPath .build/Xcode test
./Scripts/build-reader.sh
open release/PDFern-0.2.0.dmg
```

Drag PDFern into Applications. The disk image and ZIP in `release/` are local ad-hoc builds without Developer ID notarization. The checked-in project is generated from [project.yml](project.yml). Run `xcodegen generate` after changing the target definitions or adding source files.

### Try a working copy

1. Open [the interactive form](Reference/Northbank-Form.pdf). Click Full name and type a fictional answer in the edit bar. Press Return to finish or Escape to cancel.
2. Choose **Add Text**, click a blank area and enter some text. Click the text again to change or remove it. Try the Undo and Redo arrows.
3. Close and reopen the same PDF. The answers and undo history should return. Use the ellipsis menu to discard the local working copy. Clearing Recents leaves saved work intact.
4. Choose **Export** and pick a new filename. Editable PDF keeps compatible fields and text annotations. Flattened PDF paints them into the pages. Flattening does not redact sensitive content.
5. On [the image-only scan](Reference/Northbank-Scan.pdf), choose **Fill** and click a spot on the page. Manual placement works without OCR.

This version edits ordinary, printable single-line text fields and adds single-line text annotations on unrotated pages. Encrypted files, detected signatures, XFA and rotated documents are excluded from editing. Other form controls and existing annotations are outside the editor’s scope. Export can refuse a file if its structure or content cannot be verified. Keep the original in place. Moving or renaming it can prevent automatic draft lookup.

Recents stores up to 20 read-only security-scoped bookmarks in an encrypted file under the app’s Application Support folder. The key stays in the Mac keychain. A differently signed build may require renewed Keychain access. Page previews are generated in memory and skipped for encrypted files. If a bookmark is stale, locate the source again with Open PDF.

See the [product roadmap](Docs/Product.md), [design brief](Design/Style.md), [engineering evidence](Docs/Engineering.md) and [review decisions](Docs/Review.md). Milestone 3 covers OCR and scanned forms.

## Checking exports

Run `./Scripts/check-working-copy.sh` with Xcode, Python 3, qpdf and Poppler installed. It exercises both export types against both fictional fixtures and leaves the results and renderings under `.build/`.

## Prototype and experiments

Open the design reference in your browser from the repository root.

```sh
open Reference/PDFern.html
```

With macOS developer tools, Poppler and qpdf installed, run the [synthetic PDF checks](Scripts/check-probe.sh). Each run uses a fresh directory under the ignored .build folder.

```sh
./Scripts/check-probe.sh
```

The [form interoperability experiment](Docs/Engineering.md#form-interoperability-experiment) is a separate diagnostic. It deliberately exposes a PDFKit output compatibility issue observed on macOS 27.2.1. Successful reopening alone is insufficient for release.

## Development boundaries

Protect originals. Use only synthetic documents in development and tests. Keep personal profiles, keys, signatures and real documents out of source control. The app must remain useful offline. Never silently send source data to a provider, apply a signature or change a profile. Flattening annotations cannot safely remove sensitive information.
