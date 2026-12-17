<p align="center"><img src="Design/PDFern.png" width="100" alt="PDFern folded page and fern"></p>

# PDFern

A native PDF reader, editor and form assistant for Mac. Open a file immediately. Fill it from personal notes and reference documents, review uncertain answers, then save a separate copy.

**Status** — design and feasibility. This repository contains an interactive prototype, specifications, design assets, two real PDF fixtures and two Swift experiments. The native app, provider connections and production redaction verifier have yet to be built.

## Start here

1. Read the [product specification](Docs/Product.md) and [design brief](Design/Style.md).
2. Open the [interactive prototype](Reference/PDFern.html) locally. Click **Review 2 fields**, compare the addresses, enter a fictional plate and accept the answers. Approve a sample signature and preview export. For freeform input, click the profile and try “My plate is ABC 123.”
3. Review the [engineering plan and measured limitations](Docs/Engineering.md) and [Gemini Neon review decisions](Docs/Review.md).
4. Build the first native reader milestone using both [the interactive form](Reference/Northbank-Form.pdf) and [the image-only scan](Reference/Northbank-Scan.pdf). The goal is first-page display before OCR, responsive search and a quick return through Recents.

The prototype runs locally without a server or API key. It uses fictional profiles and simulated suggestions. It recognizes only email and plate edits in the sample notes. It does not open arbitrary PDFs, produce signatures or write completed documents. Reload to reset.

## Run locally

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
