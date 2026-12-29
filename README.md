<p align="center"><img src="Design/PDFern.png" width="72" alt=""></p>

# PDFern

A native PDF reader and editor for macOS 14 and later. Fill out forms, mark up pages and export a separate PDF. PDFern saves your edits in an encrypted working copy and leaves the original untouched.

[**Download PDFern 0.7.6**](https://github.com/kcverde/pdfern/releases/tag/v0.7.6) · [User guide](Docs/Guide.md) · [Build from source](#build-from-source)

![PDFern showing two possible street addresses beside a Northbank annual pass application](Docs/Screenshots/autofill-review.png)

**Autofill shows where each suggestion came from.** If two sources disagree, you choose which answer to use. Only confirmed answers go into the exported PDF. [Try the sample form](Reference/Northbank-Form.pdf).

| Mark up a PDF | Find fields on a scan |
| --- | --- |
| [![Trail guide with a highlighted turn, an underlined landmark and a circled walking time](Docs/Screenshots/markup.png)](Docs/Screenshots/markup.png) | [![PDFern in dark mode outlining eight text fields on a scanned application](Docs/Screenshots/scanned-fields.png)](Docs/Screenshots/scanned-fields.png) |

- **Scans** — Search text, adjust detected fields and save reusable blank templates. Apple Vision runs on your Mac. [Try the sample scan](Reference/Northbank-Scan.pdf).
- **Editing** — Compare PDFs side by side, add notes and signatures, combine files or reorder pages.
- **Ask PDF** — Find excerpts offline or ask questions with Apple Intelligence on supported Macs. Cloud AI is optional and requires your approval for each request.

> **Redaction is experimental.** Use it only with fictional documents. Markup, cropping and flattening cannot securely remove sensitive content.

## Installation

Download the DMG from [GitHub Releases](https://github.com/kcverde/pdfern/releases/latest), quit PDFern and drag the app into Applications. This build is ad hoc signed and has no automatic updater. Apple has not notarized it, so macOS may block it from opening.

### Build from source

Use Xcode with the macOS 26 SDK or newer and either CMake 3.31 or `uv`. Run these commands from the repository root.

```sh
./Scripts/build-reader.sh
./Scripts/check-installers.sh --standard
```

Open the DMG path printed by the build. [Running tests](Docs/Guide.md#running-tests) · [Distribution and Finder cleanup](Docs/Distribution.md#artifact-retention-and-finder)

## License

PDFern’s source code is licensed under the [Mozilla Public License 2.0](LICENSE). The PDFern name, logo and app icon are reserved for the official project. See the [branding policy](BRANDING.md) and [third-party notices](Native/Notices.txt).
