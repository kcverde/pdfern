# PDFern · Design brief

![PDFern](PDFern.png)

The document should be the first thing a person sees. For reading, leave it alone. For filling, keep the page and the evidence for the current answer in view together.

## Identity

Write **PDFern**, with PDF in capitals. A forest-green sheet folds to reveal a mint corner. The ivory fern rises from the lower left. Keep the proportions and the space between the leaves. Use the symbol at launch, in Recents and in About. It must never be stamped onto user documents.

| Asset | Use |
| --- | --- |
| [Vector mark](PDFern.svg) | Master artwork on light backgrounds |
| [Reverse mark](PDFern-Reverse.svg) | Dark backgrounds |
| [Compact vector](PDFern-Small.svg) | Simplified five-leaf mark for 16–24 pt and the project picker |
| [Transparent PNG](PDFern.png) | Documentation and general previews |
| [1024 px icon](AppIcon.png) | Initial full-square artwork for the native target. Inspect the final system mask and small sizes in the Dock before release. |

The symbol uses forest #116351, mint #6CD8AB and paper #FFFEF6. Use system rounded semibold for the name beside it. Keep a gap of one quarter of the symbol width. At small sizes show the symbol alone. Keep working controls visually separate from branding.

## Window hierarchy

**Recents.** A compact title bar, a visible Open PDF action and a drop target. Use actual page thumbnails with the name and relative edit date below. Show a discreet unresolved-field count where applicable. When previews are disabled, fall back to a generic file glyph. No permanent navigation rail. Finder opens straight into reading.

**Reader.** Native window controls and title. Hide the tab bar for one document. Keep page colors faithful in light and dark mode. Place the PDF on a cool neutral canvas with a hairline and a soft shadow. The optional page navigator opens on the leading side. Keep the page position stable as panels open and close.

**Tools.** Start with view, markup, fill, sign, pages, ask and export. Use native symbols and short text labels where room permits. Collapse secondary actions to overflow before truncating primary actions. A selection can show a nearby palette. Only one inspector occupies the trailing edge at a time. Keep a route back to the review queue.

**Fill.** Use the [Northbank example](../Reference/PDFern.html) as the visual baseline. A compact profile row opens a plain notes editor, references and instructions. The progress strip counts unique logical answers. List exceptions first. Match each item to a field on the page. A conflict shows competing values, source names, page anchors and an editable alternative. A missing answer never receives plausible filler text. Let the user move directly to the next unresolved field. The bottom action should always say what it will do.

**Sign and export.** Preview signer, placement and date separately from answer acceptance. A change to signed content returns the document to a state requiring approval. Show the real destination, selected pages, output type and protection settings before exporting. Use a hatched preview and the word “Redact” for pending removal, distinct from a solid markup rectangle. A redaction workflow needs its own review, verification and explicit completion state.

## Starting tokens

| Role | Light | Dark |
| --- | --- | --- |
| Window | #FAFAFC | #24262C |
| Inspector surface | #FFFFFF | #33353D |
| Canvas | #E7E8EB | #15161A |
| Text | #20232A | #F3F4F8 |
| Supporting text | #656974 | #B7BBC7 |
| Action text | #325BCB | #A6BEFF |
| Primary button | White on #315ECD | White on #315ECD |
| Ready | #19795C with check | #71D4B8 with check |
| Review | #995708 with warning | #FFCA79 with warning |

Use system text at 13 pt for controls, 12 pt for secondary labels and 16 pt semibold for inspector headings. Start at 260–310 pt for the inspector with 16 pt padding, 8 pt gaps and 10 pt group corners. The reference compresses these dimensions to fit an embedded preview. Use an inspector sheet on narrow windows. Preserve form typography in the document itself. Northbank's landscape, serif title and green section labels belong only to the fixture.

On white paper, use #225390 ink over #EFF6FC for provisional answers, #844906 on #FFF6E2 with an exclamation symbol for conflicts and a dashed outline for missing fields. Use a distinct solid focus ring. On colored scans, ensure label legibility using an adaptive backing. Keep review decoration out of exports.

## Behavior to evaluate

- Favor direct manipulation. Move the viewport only enough to reveal the selected field. Use interruptible 150–200 ms transitions for panels and immediate updates for typing and scrolling. Under Reduce Motion, skip animated travel.
- Pair every status color with an icon and a spoken status. Test contrast in the actual compositions, including Increase Contrast. Preserve VoiceOver focus through OCR updates. Make every contextual command available in a menu.
- Check keyboard traversal on a mixed form, including right-to-left labels and compound fields. Do not steal focus when recognition finishes.
- Write precise actions such as “Compare sources”, “Use this address” and “Approve 2 placements”. Prefer “No matching detail” to a confidence score. Always indicate local or cloud processing before sensitive data leaves the Mac.
