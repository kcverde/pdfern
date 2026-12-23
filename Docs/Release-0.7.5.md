# PDFern 0.7.5 · Build 14

This update improves Autofill and makes typing in large forms faster. It supports Apple silicon and Intel Macs running macOS 14 or later.

## Changes since 0.7.4

- Basic matching keeps initials and suffixes in names such as “Maya A. Chen” and “Maya Chen, Jr.” Review these names individually before accepting them.
- Street addresses keep apartment numbers after abbreviations, as in “42 Cedar St. Apt 5”.
- Adding spaces around a session-only answer no longer makes it eligible for profile updates, even after reopening the draft.
- PDFern reuses form field lookups while you type and checks that text fits every occurrence of a repeated field.

Existing drafts keep their saved answers. Check names and apartment numbers in older drafts before exporting.

## Installation

Download [PDFern-0.7.5.dmg](https://github.com/kcverde/pdfern/releases/download/v0.7.5/PDFern-0.7.5.dmg), quit PDFern, open the disk image and drag PDFern into Applications. Choose **Replace** when prompted. The ZIP contains the same app.

This build is ad hoc signed and has no automatic updater or Apple notarization. macOS may block it from opening or ask for Keychain access again. See [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445).
