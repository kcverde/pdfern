"""Synthetic adversarial fixtures and independent checks of Poppler output."""
import json
import sys
from pathlib import Path

import reportlab
from PIL import Image, ImageChops, ImageDraw, ImageFont
from pypdf import PdfReader, PdfWriter
from pypdf.generic import (
    ArrayObject, DecodedStreamObject, DictionaryObject, NameObject as Name,
    NumberObject as Number, RectangleObject, TextStringObject as Text,
)
from reportlab.pdfgen.canvas import Canvas


def make():
    # A scanned line whose embedded, deliberately wrong OCR would mask the image.
    scan = Image.new("RGB", (880, 120), "white")
    font = ImageFont.truetype(str(Path(reportlab.__file__).parent / "fonts/Vera.ttf"), 64)
    ImageDraw.Draw(scan).text((40, 16), "Violet Harbor", font=font, fill="black")
    mixed = Canvas(str(root / "mismatch.pdf"), pagesize=(320.5, 210.75))
    mixed.drawInlineImage(scan, 20, 100, 280, 38)
    mixed.setFont("Helvetica", 26)
    mixed.drawString(24, 108, "Obsolete heading", mode=3)
    mixed.showPage()
    mixed.setFont("Helvetica", 18)
    mixed.drawString(40, 100, "Public control")
    mixed.showPage()
    mixed.save()

    # A rotated, offset crop with overlapping marks. The second fixture deliberately
    # changes physical units, which the restricted writer must reject.
    page = Canvas(str(root / "offset-art.pdf"), pagesize=(300, 240), pageCompression=0)
    page.setFillColorRGB(1, 0, 0)
    page.rect(-18, 30, 78, 40, fill=1, stroke=0)
    page.drawString(-9, 40, "PRIVATE")
    page.setFillColorRGB(0, 0, 1)
    page.rect(120, 110, 30, 20, fill=1, stroke=0)
    page.linkURL("https://example.invalid/PRIVATE", (10, 40, 40, 54), relative=0)
    page.showPage()
    page.save()
    offset = PdfWriter(clone_from=root / "offset-art.pdf")
    leaf = offset.pages[0]
    leaf.mediabox = RectangleObject((-40, -30, 260, 210))
    leaf.cropbox = RectangleObject((-18, -10, 222, 190))
    leaf.rotate(270)
    offset.write(root / "offset.pdf")
    leaf[Name("/UserUnit")] = Number(2)
    offset.write(root / "unsupported.pdf")

    c = Canvas(str(root / "art.pdf"), pagesize=(360, 400), pageCompression=0)
    for i in range(4):
        c.setFillColorRGB(1, 0, 0)
        c.rect(58, 173, 159, 123, fill=1, stroke=0)
        c.setFillColorRGB(0, 0, 0)
        c.drawString(64, 277, "CANARY")
        c.saveState()
        c.setFillAlpha(.4)
        c.setFillColorRGB(1, 1, 1)
        c.rect(58, 270, 100, 25, fill=1, stroke=0)
        c.restoreState()
        c.drawString(64, 256, "GHOST", mode=3)
        c.drawString(64, 237, "Split")
        c.drawString(64, 222, "across")
        c.drawString(2, 80, "EDGE")
        c.saveState()
        c.translate(185, 202)
        c.rotate(90)
        c.drawString(0, 0, "TURNED")
        c.restoreState()
        c.setFillColorRGB(0, 0, 1)
        c.rect(260, 100, 32, 24, fill=1, stroke=0)
        c.setFillColorRGB(0, .8, 0)
        c.rect(90, 326, 50, 15, fill=1, stroke=0)
        c.textAnnotation("COMMENT", Rect=(188, 219, 205, 235))
        c.acroForm.textfield(name="shared", value="REPEAT", x=70, y=180, width=100, height=20)
        c.showPage()
    c.save()
    writer = PdfWriter(clone_from=root / "art.pdf")
    layer = writer._add_object(DictionaryObject({Name("/Type"): Name("/OCG"), Name("/Name"): Text("LAYER")}))
    writer.root_object[Name("/OCProperties")] = DictionaryObject({
        Name("/OCGs"): ArrayObject([layer]),
        Name("/D"): DictionaryObject({Name("/OFF"): ArrayObject([layer]), Name("/Order"): ArrayObject([layer])}),
    })
    for i, page in enumerate(writer.pages):
        page.cropbox = RectangleObject((20, 40, 320, 360))
        page.rotate(90 * i)
        thumb = DecodedStreamObject()
        thumb.set_data(b"THUMB-SECRET")
        thumb.update({Name("/Type"): Name("/XObject"), Name("/Subtype"): Name("/Image"),
                      Name("/Width"): Number(4), Name("/Height"): Number(1),
                      Name("/ColorSpace"): Name("/DeviceRGB"), Name("/BitsPerComponent"): Number(8)})
        page[Name("/Thumb")] = writer._add_object(thumb)
        page["/Resources"][Name("/Properties")] = DictionaryObject({Name("/Private"): layer})
        contents = page.get_contents()
        contents.set_data(contents.get_data() + b"\n/OC /Private BDC BT /F1 9 Tf 60 260 Td (ALTERNATE) Tj ET EMC\n")
        page.replace_contents(contents)
    writer.add_attachment("original.pdf", (root / "art.pdf").read_bytes())
    writer.add_metadata({"/Title": "HISTORY"})
    writer.write(root / "prior.pdf")
    prior = (root / "prior.pdf").read_bytes()
    trailer = PdfReader(root / "prior.pdf").trailer
    prev = int(prior.rsplit(b"startxref", 1)[1].split()[0])
    info = trailer.raw_get("/Info").idnum
    catalog = trailer.raw_get("/Root").idnum
    revision = f"{info} 0 obj\n<< /Title (REVISION) >>\nendobj\n".encode()
    xref = (f"xref\n{info} 1\n{len(prior):010} 00000 n \ntrailer\n"
            f"<< /Size {trailer['/Size']} /Root {catalog} 0 R /Info {info} 0 R /Prev {prev} >>\n"
            f"startxref\n{len(prior)+len(revision)}\n%%EOF\n").encode()
    (root / "trial.pdf").write_bytes(prior + revision + xref)
    assert PdfReader(root / "trial.pdf").metadata.title == "REVISION"
    assert (root / "trial.pdf").read_bytes().count(b"%%EOF") >= 2


def verify():
    doc = PdfReader(root / "copy.pdf", strict=True)
    assert len(doc.pages) == 4 and not doc.attachments and not doc.metadata
    assert not (root / "text.txt").read_bytes().strip()
    graph = json.loads((root / "graph.json").read_text())
    assert len(graph["pages"]) == 4 and not graph["acroform"]["hasacroform"]
    assert graph["qpdf"][0]["maxobjectid"] == 14
    assert len(list(root.glob("image-*.png"))) == 4
    for i, page in enumerate(doc.pages):
        assert set(page) == {"/Type", "/Parent", "/MediaBox", "/Resources", "/Contents"}
        assert set(page["/Resources"]) == {"/XObject"}
        assert len(page.images) == 1
        assert set(page["/Resources"]["/XObject"]["/I"]) == {
            "/Type", "/Subtype", "/ColorSpace", "/Width", "/Height", "/BitsPerComponent", "/Filter"}
        for obj in (page.get_contents(), page["/Resources"]["/XObject"]["/I"]):
            data = obj.get_data()
            for word in b"CANARY GHOST TURNED COMMENT REPEAT HISTORY REVISION ALTERNATE THUMB-SECRET".split():
                assert word not in data
        for path in [root / f"image-{i:03}.png", root / f"render-{i+1}.png"]:
            pic = Image.open(path).convert("RGB").rotate(90*i, expand=True)
            assert pic.size == (900, 960)
            # Original crop coordinates at 3 pixels/pt. Include the two-point bleed.
            for box in [(107, 185, 598, 568), (0, 715, 71, 905)]:
                assert pic.crop(box).getbbox() is None, (path, box)
            assert pic.getpixel((768, 744))[2] > 230 and pic.getpixel((768, 744))[0] < 15, path
            assert pic.getpixel((270, 84))[1] > 170 and pic.getpixel((270, 84))[0] < 15, path
            # All other areas must be white, including the space outside the crop.
            for box in [(100, 178, 606, 574), (0, 710, 78, 912), (712, 700, 824, 792), (200, 46, 370, 112)]:
                pic.paste("white", box)
            assert ImageChops.difference(pic, Image.new("RGB", pic.size, "white")).getbbox() is None, path
    offset = PdfReader(root / "offset-copy.pdf", strict=True).pages[0]
    assert not offset.annotations and not offset.extract_text()
    assert b"PRIVATE" not in (root / "offset-copy.pdf").read_bytes()
    pic = offset.images[0].image.convert("RGB").rotate(270, expand=True)
    assert pic.size == (720, 600)
    assert pic.crop((0, 356, 239, 484)).getbbox() is None
    assert pic.getpixel((460, 210)) == (0, 0, 255)
    pic.paste("white", (0, 350, 245, 490))
    pic.paste("white", (410, 175, 510, 245))
    assert ImageChops.invert(pic).getbbox() is None
    print("Negative crop origin, overlapping masks and link removal passed.")
    check = PdfReader(root / "checked.pdf", strict=True)
    assert len(check.pages) == 2 and not any(p.extract_text() for p in check.pages)
    assert float(check.pages[0].mediabox.width) == 320.5
    # Nothing from the original visible ink may survive outside the solid black mask.
    visible = check.pages[0].images[0].image.convert("RGB")
    difference = ImageChops.invert(visible)
    box = difference.getbbox()
    assert box and visible.crop(box).getbbox() is None
    assert ImageChops.invert(check.pages[1].images[0].image.convert("RGB")).getbbox()
    print("Contradictory hidden OCR, fractional dimensions and unmarked page passed.")
    print("All four rotations passed object, text, decoded image and independent rendering checks.")


root = Path(sys.argv[2])
{"make": make, "verify": verify}[sys.argv[1]]()
