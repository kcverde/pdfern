# PDFern 0.7.3 · Build 12

This local release improves Autofill and speeds up typing and saving on large forms. It supports Apple silicon and Intel Macs running macOS 14 or later.

## Changes since 0.7.2

- Confirming an unchanged Autofill answer keeps it tied to its source. Switching profiles clears that answer and keeps it out of the other person's suggested profile updates.
- In Fill, **Apply** or Return accepts the displayed Ready suggestion for that field. If the suggestion needs review, PDFern opens the answer and its evidence.
- PDFern preserves the original colors of form fields and skips unnecessary redraws while typing.
- Autosave checks the saved draft’s identity without decoding the previous undo history on each save.
- PDFern pauses printing while Autofill suggestions are visible on the page.

If you reuse an older draft for another person, check its answers first. Earlier versions could mark an unchanged answer as manual, and PDFern preserves manual answers when switching profiles.

## Installation

Quit PDFern and drag the app from the disk image into Applications. The ZIP contains the same app. This local build is ad hoc signed, has no automatic updater and is not notarized by Apple. macOS may ask for Keychain access again.
