<p align="center"><img src="Design/PDFern.png" width="100" alt="PDFern folded page and fern"></p>

# PDFern

A native PDF reader, editor and form assistant for Mac. Open a file immediately. Fill it from personal notes and reference documents, review uncertain answers, then save a separate copy.

**Milestone 1 · Native reader** — Open a local PDF from Finder, drop it on a PDFern window or press ⌘O. Browse thumbnails with ⌘1, jump to a page, change the page layout, select text and search with ⌘F. Use ⌘G and ⇧⌘G to cycle through matches. Press ⌘R for Recents.

The reader is offline and read-only. PDFKit can recognize some scanned text on supported Macs. Dedicated OCR, editing, working copies, export and profile assistance are later milestones. The [interactive prototype](Reference/PDFern.html) illustrates the future form workflow with fictional data and simulated suggestions.

## Build and install

Open [PDFern.xcodeproj](PDFern.xcodeproj) in Xcode and run the PDFern scheme, or use these commands from the repository root with full Xcode selected. The project targets macOS 14 or newer and uses the Swift 6.2 or newer compiler. No external runtime packages or API keys are needed.

```sh
xcodebuild -project PDFern.xcodeproj -scheme PDFern -destination 'platform=macOS' -derivedDataPath .build/Xcode test
./Scripts/build-reader.sh
open release/PDFern.dmg
```

Drag PDFern into Applications. The disk image and ZIP in `release/` are local ad-hoc builds without Developer ID notarization. The checked-in project is generated from [project.yml](project.yml). Run `xcodegen generate` after changing the target definitions or adding source files.

### Try the reader

1. Open [the interactive form](Reference/Northbank-Form.pdf) and search for “address”. Check the three matches and jump between them. The eight fields should be read-only.
2. Open [the image-only scan](Reference/Northbank-Scan.pdf). Verify that it displays independently of text recognition. Try Fit Page (⌘9) and Fit Width (⌘8).
3. Quit and reopen PDFern. Reopen either tile, hide previews or clear the history. Clearing history leaves both sources in place.

Recents stores up to 20 read-only security-scoped bookmarks in an encrypted file under the app’s Application Support folder. The key stays in the Mac keychain. A differently signed build may require renewed Keychain access. Page previews are generated in memory and skipped for encrypted files. If a bookmark is stale, locate the source again with Open PDF.

See the [product roadmap](Docs/Product.md), [design brief](Design/Style.md), [engineering evidence](Docs/Engineering.md) and [review decisions](Docs/Review.md). Next is Milestone 2, editing on a separate working copy.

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
