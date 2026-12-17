import Foundation
import PDFKit

@main
struct RedactionProbe {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = folder.appendingPathComponent("trial.pdf")
        let bytes = try Data(contentsOf: source)
        let search = RedactionSearch(source: bytes, answers: Answers(), scans: [:])
        for (needle, count) in [
            ("CANARY", 4), ("GHOST", 4), ("REPEAT", 4), ("COMMENT", 4), ("Split across", 4),
        ] {
            let hits = try search.hits(query: needle)
            print("Matches", needle, hits.count)
            guard hits.count == count, hits.allSatisfy({ !$0.regions.isEmpty }),
                needle != "Split across" || hits.allSatisfy({ $0.regions.count == 2 })
            else { throw CopyError.incompatible }
        }
        var draft = Draft(stamp: try SourceStamp(source), source: bytes)
        // The entire secret area, plus a separate clipped strip along the crop edge.
        draft.answers.redactions = (0..<4).flatMap { page in
            [
                RedactionRegion(page: page, bounds: CGRect(x: 57.5, y: 172.5, width: 160, height: 124)),
                RedactionRegion(page: page, bounds: CGRect(x: 20, y: 60, width: 22, height: 60)),
            ]
        }
        let copy = try RedactedPDF.build(source: bytes, draft: draft, version: UUID())
        try PDFDestinationWriter.write(
            to: folder.appendingPathComponent("copy.pdf"), original: source, verifyStaging: true
        ) {
            try RasterVerifier.check(copy)
            return copy.bytes
        }
        guard try Data(contentsOf: source) == bytes else { throw CopyError.changed }
        for name in ["offset", "unsupported"] {
            let url = folder.appendingPathComponent(name + ".pdf")
            let input = try Data(contentsOf: url)
            var example = Draft(stamp: try SourceStamp(url), source: input)
            example.answers.redactions = [
                RedactionRegion(page: 0, bounds: CGRect(x: -18, y: 30, width: 43, height: 40)),
                RedactionRegion(page: 0, bounds: CGRect(x: 18, y: 30, width: 42, height: 40)),
            ]
            do {
                let built = try RedactedPDF.build(source: input, draft: example, version: UUID())
                guard name == "offset" else { throw CopyError.invalidOutput }
                try built.bytes.write(
                    to: folder.appendingPathComponent("offset-copy.pdf"), options: .withoutOverwriting)
            } catch CopyError.incompatible where name == "unsupported" {
                print("Unsupported page units refused.")
            }
        }
        let mixed = folder.appendingPathComponent("mismatch.pdf")
        let scan = try Data(contentsOf: mixed)
        let lookup = RedactionSearch(source: scan, answers: Answers(), scans: [:])
        guard try !lookup.hits(query: "Obsolete").isEmpty else { throw CopyError.invalidOutput }
        let visible = try await lookup.review(query: "Violet Harbor", on: nil, language: .automatic) { _, _ in }
        guard visible.missed.isEmpty, let hit = visible.hits.first(where: { $0.kind.contains("OCR") }) else {
            throw CopyError.noFields
        }
        var scanned = Draft(stamp: try SourceStamp(mixed), source: scan)
        scanned.answers.redactions = hit.regions
        let checked = try RedactedPDF.build(source: scan, draft: scanned, version: UUID())
        try checked.bytes.write(to: folder.appendingPathComponent("checked.pdf"), options: .withoutOverwriting)
    }
}
