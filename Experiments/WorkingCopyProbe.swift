import CryptoKit
import PDFKit

@main
struct WorkingCopyProbe {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        for name in ["Form", "Scan"] {
            let url = URL(fileURLWithPath: "Reference/Northbank-\(name).pdf")
            let bytes = try Data(contentsOf: url)
            var draft = Draft(stamp: try SourceStamp(url), source: bytes)
            if name == "Form" {
                draft.answers.fields = ["fullName": "Maya Chen", "plate": "ABC 123"]
            }
            draft.answers.overlays = [
                OverlayText(page: 0, bounds: CGRect(x: 40, y: 85, width: 180, height: 22), text: "Fern4827")
            ]
            draft.signatures = [
                VisualSignature(
                    art: try .typed("Maya Chen"), page: 0, bounds: CGRect(x: 235, y: 85, width: 144, height: 36)
                )
            ]
            for kind in ExportKind.allCases {
                let job = ExportJob(source: bytes, draft: draft, kind: kind)
                let output = folder.appendingPathComponent("\(name)-\(kind).pdf")
                try job.write(to: output, original: url)
                let check = try Data(contentsOf: url)
                precondition(SHA256.hash(data: check) == SHA256.hash(data: bytes))
                print("Verified", output.lastPathComponent)
            }
        }
    }
}
