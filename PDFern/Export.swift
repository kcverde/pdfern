import AppKit
import CryptoKit
import PDFKit

enum ExportKind: String, CaseIterable {
    case editable = "Editable PDF"
    case flat = "Flattened PDF"
}

enum Form {
    static func supported(_ pdf: PDFDocument, allowRotation: Bool = false) throws {
        guard !pdf.isEncrypted, pdf.allowsDocumentChanges, pdf.allowsFormFieldEntry,
            let catalog = pdf.documentRef?.catalog
        else { throw CopyError.protected }
        var form: CGPDFDictionaryRef?
        var object: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(catalog, "Perms", &object) { throw CopyError.protected }
        if CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form {
            var visited = Set<CGPDFDictionaryRef>()
            try checkFields(form, key: "Fields", depth: 0, visited: &visited)
            var flags: CGPDFInteger = 0
            if CGPDFDictionaryGetObject(form, "XFA", &object)
                || (CGPDFDictionaryGetInteger(form, "SigFlags", &flags) && flags != 0)
            {
                throw CopyError.protected
            }
        }
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), allowRotation || page.rotation == 0 else {
                throw CopyError.incompatible
            }
            for widget in page.annotations where widget.type == "Widget" {
                if widget.widgetFieldType.rawValue == "Sig" || widget.widgetFieldType.rawValue == "/Sig" {
                    throw CopyError.protected
                }
            }
        }
    }

    // A certificate field may be invisible or have no page widget.
    private static func checkFields(
        _ node: CGPDFDictionaryRef, key: String, depth: Int, visited: inout Set<CGPDFDictionaryRef>
    ) throws {
        var children: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(node, key, &children), let children else { return }
        guard depth < 32 else { throw CopyError.protected }
        for index in 0..<CGPDFArrayGetCount(children) {
            var field: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(children, index, &field), let field else { throw CopyError.protected }
            guard visited.insert(field).inserted else { continue }
            var type: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(field, "FT", &type), let type, String(cString: type) == "Sig" {
                throw CopyError.protected
            }
            try checkFields(field, key: "Kids", depth: depth + 1, visited: &visited)
        }
    }

    static func widgets(_ pdf: PDFDocument) -> [PDFAnnotation] {
        (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }
            .filter {
                $0.type == "Widget" && $0.widgetFieldType == .text && !$0.isPasswordField && !$0.isReadOnly
                    && !$0.hasComb && !$0.isMultiline && $0.shouldDisplay && $0.shouldPrint
                    && !($0.fieldName ?? "").isEmpty
            }
    }

    static func overlay(_ item: OverlayText) -> PDFAnnotation {
        let text = PDFAnnotation(bounds: item.bounds, forType: .freeText, withProperties: nil)
        text.userName = "PDFern"
        text.contents = item.text
        text.font = NSFont(name: "Helvetica", size: 12)
        text.fontColor = .black
        text.color = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        text.border = border
        // Leading whitespace makes PDFKit serialize /DA as a PDF string instead of a name.
        text.setValue(" /Helvetica 12 Tf 0 g", forAnnotationKey: .defaultAppearance)
        return text
    }

    static func fits(_ text: String, in bounds: CGRect, font: NSFont?) -> Bool {
        let font = font.flatMap { $0.pointSize > 0 ? $0 : nil } ?? NSFont.systemFont(ofSize: 10)
        return !text.contains(where: \.isNewline)
            && (text as NSString).size(withAttributes: [.font: font]).width + 6 <= bounds.width
            && font.capHeight - font.descender <= bounds.height
    }

    @discardableResult
    static func apply(_ snapshot: Answers, to pdf: PDFDocument) throws -> Answers {
        let answers = snapshot.forOutput
        let fields = Dictionary(grouping: widgets(pdf)) { $0.fieldName ?? "" }
        for (name, value) in answers.fields {
            guard let group = fields[name] else { throw CopyError.incompatible }
            for field in group {
                guard field.maximumLength <= 0 || value.utf16.count <= field.maximumLength,
                    fits(value, in: field.bounds, font: field.font)
                else { throw CopyError.overflow }
                field.widgetStringValue = value
            }
        }
        for mark in answers.marks ?? [] {
            guard mark.tool != .select, let page = pdf.page(at: mark.page),
                page.bounds(for: .cropBox).insetBy(dx: -0.001, dy: -0.001).contains(mark.bounds)
            else { throw CopyError.invalidOutput }
            if mark.tool.needsText
                && !fits(mark.text, in: mark.bounds, font: NSFont(name: "Helvetica", size: 12))
            {
                throw CopyError.overflow
            }
            page.addAnnotation(mark.annotation())
        }
        for item in answers.overlays {
            guard let page = pdf.page(at: item.page),
                page.bounds(for: .cropBox).insetBy(dx: -0.001, dy: -0.001).contains(item.bounds),
                fits(item.text, in: item.bounds, font: NSFont(name: "Helvetica", size: 12))
            else { throw CopyError.overflow }
            page.addAnnotation(overlay(item))
        }
        return answers
    }
}

struct ExportJob {
    let source: Data
    let draft: Draft
    let kind: ExportKind

    // PDFKit burn-in removes page widgets but can leave the AcroForm field tree.
    // Re-emit the painted pages without the document catalog or annotations.
    private func flatten(_ data: Data) throws -> Data {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider),
            pdf.numberOfPages > 0
        else { throw CopyError.invalidOutput }
        let bytes = NSMutableData()
        guard let consumer = CGDataConsumer(data: bytes),
            let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw CopyError.invalidOutput }
        for number in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: number), page.rotationAngle == 0 else { throw CopyError.incompatible }
            var media = page.getBoxRect(.mediaBox)
            var crop = page.getBoxRect(.cropBox)
            context.beginPDFPage(
                [
                    kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size),
                    kCGPDFContextCropBox as String: Data(bytes: &crop, count: MemoryLayout<CGRect>.size),
                ] as CFDictionary)
            context.drawPDFPage(page)
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }

    func render() throws -> Data {
        guard !draft.answers.hasRedactions else { throw CopyError.pendingRedactions }
        guard let pdf = PDFDocument(data: source), Data(SHA256.hash(data: source)) == draft.digest
        else { throw CopyError.invalidOutput }
        try Form.supported(pdf)
        let answers = try Form.apply(draft.answers, to: pdf)
        for signature in draft.signatures ?? [] {
            try signature.validate(in: pdf)
            for annotation in signature.annotations() {
                pdf.page(at: signature.page)?.addAnnotation(annotation)
            }
        }
        guard
            let bytes = pdf.dataRepresentation(options: [
                PDFDocumentWriteOption.burnInAnnotationsOption: kind == .flat
            ])
        else { throw CopyError.invalidOutput }
        let result = kind == .editable ? try PDFKitOutput.completeFontLengths(bytes) : try flatten(bytes)
        guard let copy = PDFDocument(data: result), copy.pageCount == pdf.pageCount, !copy.isEncrypted,
            let provider = CGDataProvider(data: result as CFData),
            let independent = CGPDFDocument(provider),
            independent.numberOfPages == pdf.pageCount
        else { throw CopyError.invalidOutput }
        for index in 0..<pdf.pageCount {
            guard let page = copy.page(at: index), let original = pdf.page(at: index),
                let check = independent.page(at: index + 1),
                page.bounds(for: .mediaBox) == original.bounds(for: .mediaBox),
                page.bounds(for: .cropBox) == original.bounds(for: .cropBox),
                page.rotation == original.rotation
            else { throw CopyError.invalidOutput }
            if kind == .flat {
                func checkText(_ value: String, in bounds: CGRect) throws {
                    let expected = value.filter { !$0.isWhitespace }
                    if expected.isEmpty { return }
                    let actual = page.selection(for: bounds.insetBy(dx: -1, dy: -1))?.string ?? ""
                    guard actual.filter({ !$0.isWhitespace }).contains(expected) else {
                        throw CopyError.invalidOutput
                    }
                }
                for widget in original.annotations where widget.type == "Widget" {
                    if let name = widget.fieldName, let value = answers.fields[name] {
                        try checkText(value, in: widget.bounds)
                    }
                }
                for mark in answers.marks ?? [] where mark.page == index && mark.tool.needsText {
                    try checkText(mark.text, in: mark.bounds)
                }
                for item in answers.overlays where item.page == index {
                    try checkText(item.text, in: item.bounds)
                }
                for mark in draft.signatures ?? [] where mark.page == index {
                    if let date = mark.date { try checkText(date, in: mark.dateBounds) }
                }
                var annotations: CGPDFArrayRef?
                guard page.annotations.isEmpty, let dict = check.dictionary,
                    !CGPDFDictionaryGetArray(dict, "Annots", &annotations)
                        || annotations.map(CGPDFArrayGetCount) == 0
                else { throw CopyError.invalidOutput }
            } else {
                for signature in draft.signatures ?? [] where signature.page == index {
                    if let date = signature.date {
                        guard
                            page.annotations.contains(where: {
                                $0.type == "FreeText" && $0.contents == date && $0.hasAppearanceStream
                                    && $0.bounds.intersects(signature.dateBounds)
                            })
                        else { throw CopyError.invalidOutput }
                    }
                    guard
                        page.annotations.contains(where: {
                            $0.type == "Ink" && !$0.bounds.intersection(signature.bounds).isEmpty
                                && !($0.paths ?? []).isEmpty
                        })
                    else { throw CopyError.invalidOutput }
                }
                guard page.annotations.count == original.annotations.count else {
                    throw CopyError.invalidOutput
                }
                for item in answers.overlays where item.page == index {
                    guard
                        page.annotations.contains(where: {
                            $0.type == "FreeText" && $0.contents == item.text && $0.hasAppearanceStream
                        })
                    else { throw CopyError.invalidOutput }
                }
            }
        }
        if kind == .editable {
            let fields = Form.widgets(copy)
            for (name, value) in answers.fields {
                let group = fields.filter { $0.fieldName == name }
                guard !group.isEmpty,
                    group.allSatisfy({ ($0.widgetStringValue ?? "") == value && $0.hasAppearanceStream })
                else { throw CopyError.invalidOutput }
            }
        } else if let catalog = independent.catalog {
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            if CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
                CGPDFDictionaryGetArray(form, "Fields", &fields), let fields, CGPDFArrayGetCount(fields) > 0
            {
                throw CopyError.invalidOutput
            }
        }
        return result
    }

    func write(to url: URL, original: URL) throws {
        try PDFDestinationWriter.write(to: url, original: original, render: render)
    }
}

enum PDFDestinationWriter {
    static func verify(_ staged: URL, against bytes: Data) throws {
        let handle = try FileHandle(forReadingFrom: staged)
        defer { try? handle.close() }
        var offset = bytes.startIndex
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= bytes.endIndex - offset, chunk == bytes[offset..<offset + chunk.count] else {
                throw CopyError.invalidOutput
            }
            offset += chunk.count
        }
        guard offset == bytes.endIndex else { throw CopyError.invalidOutput }
    }

    static func write(to url: URL, original: URL?, verifyStaging: Bool = false, render: () throws -> Data)
        throws
    {
        guard url.isFileURL,
            url.resolvingSymlinksInPath().standardizedFileURL
                != original?.resolvingSymlinksInPath().standardizedFileURL,
            !FileManager.default.fileExists(atPath: url.path)
        else { throw CopyError.destination }
        func currentDigest() throws -> Data? {
            guard let original, FileManager.default.fileExists(atPath: original.path) else { return nil }
            return try Data(SHA256.hash(data: Data(contentsOf: original, options: .mappedIfSafe)))
        }
        let before = try currentDigest()
        let bytes = try render()
        let manager = FileManager.default
        let folder = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: url, create: true)
        defer { try? manager.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("copy.pdf")
        try bytes.write(to: temporary, options: .withoutOverwriting)
        guard try currentDigest() == before
        else { throw CopyError.changed }
        if verifyStaging { try verify(temporary, against: bytes) }
        try Task.checkCancellation()
        guard renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
