# PDFern 0.7.2 · Build 11

This local Mac release improves draft recovery, Autofill and page organization. It includes a universal app for Apple silicon and Intel Macs running macOS 14 or later.

## Changes since 0.7.1

- **Working copies.** A stale window can no longer overwrite a newer draft or recreate a discarded one after a save conflict. If only a file’s timestamp changed, you can discard the restored draft and continue editing in the same window.
- **Autofill.** Reopening a review respects excluded reference files. Switching profiles resets skipped fields. Apartment numbers stay with street addresses, and uncertain splits require review. Changes to a scanned field’s role or caption clear obsolete matches.
- **Profile updates.** The app appends only the exact values you checked. After Undo, Redo or a profile change, review and select the facts again.
- **Signing.** Canceling a signature move keeps the approved signature and date. Editing the document still revokes signature approval, even if you cancel typing.
- **Saving and exporting.** Save updates the local draft. Save As creates a separate PDF. Unfinished Autofill edits stay available for correction and out of exported copies. The organizer warns before including edited forms with missing required fields.
- **Page organization.** Opening large forms, importing documents and saving copies run in the background. You can cancel work in progress. The PDF writer also preserves fixed-width cross-reference rows when repairing font streams.

## Installation and limits

Quit PDFern, open the disk image and drag PDFern to Applications. Use the ZIP as an alternative. The app is signed locally and has no automatic updater or Apple notarization. A change of signature may prompt for Keychain access.

Before reusing an older draft for another person, check for answers left as plain text by earlier versions. Avoid editing the same draft concurrently with an older build. Permanent redaction saving stays disabled pending independent assessment.
