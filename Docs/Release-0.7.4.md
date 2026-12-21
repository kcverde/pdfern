# PDFern 0.7.4 · Build 13

This update fixes two Autofill problems and reduces delays when you open another document during autosave. It supports Apple silicon and Intel Macs running macOS 14 or later.

## Changes since 0.7.3

- If you edit an Autofill suggestion and return to the original value, PDFern keeps it tied to its source. Switching profiles clears that answer, even if you added spaces around it.
- Basic matching no longer treats “Email address” as a street address or “Company name” as a person’s full name.
- Autosave now prepares the undo history before locking the shared drafts folder, so other documents can open during that work.

Check older drafts before reusing them for someone else. Earlier versions could mark a suggestion as a manual answer. PDFern preserves manual answers when you switch profiles.

## Installation

Quit PDFern, open the disk image and drag PDFern into Applications. Choose **Replace** when prompted. The ZIP contains the same app.

This local build is ad hoc signed and has no automatic updater or Apple notarization. macOS may ask for Keychain access again.
