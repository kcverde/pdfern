// Check the exact feed and archive with the public key from the built application.
// No Keychain access or updater execution is needed on the verification machine.
import CryptoKit
import Foundation

enum VerificationError: Error { case invalidConfiguration, badFeed, badArchive }

func verify() throws {
    guard CommandLine.arguments.count == 2 else { throw VerificationError.invalidConfiguration }
    let run = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let info = run.appendingPathComponent("PDFern.app/Contents/Info.plist")
    let output = run.appendingPathComponent("output")
    guard
        let config = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil)
            as? [String: Any],
        let encoded = config["SUPublicEDKey"] as? String, let data = Data(base64Encoded: encoded),
        data.count == 32,
        let feed = config["SUFeedURL"] as? String, let link = URL(string: feed), link.scheme == "https",
        let version = config["CFBundleShortVersionString"] as? String,
        let build = config["CFBundleVersion"] as? String,
        [
            "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SURequireFeedBundleIdentifier",
            "SUEnableInstallerLauncherService",
        ].allSatisfy({ config[$0] as? Bool == true }),
        [
            "SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUEnableSystemProfiling",
            "SUAllowsPackageUpdates", "SUEnableJavaScript", "SUAllowsKeyRotationBeforeExtraction",
        ].allSatisfy({
            config[$0] as? Bool == false
        }),
        config["SUSignedFeedFailureExpirationInterval"] as? Int == 0
    else { throw VerificationError.invalidConfiguration }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: data)
    let file = try Data(contentsOf: output.appendingPathComponent("appcast.xml"))
    let xml = String(decoding: file, as: UTF8.self)
    guard
        let trailer = xml.firstMatch(
            of: #/<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+/=]+)\nlength: (\d+)\n-->\s*$/#),
        let length = Int(trailer.2), length == xml[..<trailer.range.lowerBound].utf8.count,
        let signature = Data(base64Encoded: String(trailer.1)),
        key.isValidSignature(signature, for: file.prefix(length)),
        xml.contains("<sparkle:bundleIdentifier>com.kverde.PDFern</sparkle:bundleIdentifier>"),
        xml.contains("<sparkle:version>\(build)</sparkle:version>")
    else { throw VerificationError.badFeed }
    let archive = "PDFern-\(version).zip"
    let bytes = try Data(contentsOf: output.appendingPathComponent(archive), options: .mappedIfSafe)
    guard
        let enclosure = xml.firstMatch(
            of: #/<enclosure url="([^"]+)" length="(\d+)" [^>]+sparkle:edSignature="([A-Za-z0-9+/=]+)"/#),
        enclosure.1 == link.deletingLastPathComponent().appendingPathComponent(archive).absoluteString,
        Int(enclosure.2) == bytes.count, let stamp = Data(base64Encoded: String(enclosure.3)),
        key.isValidSignature(stamp, for: bytes)
    else { throw VerificationError.badArchive }
    print("Verified signed appcast and archive for PDFern \(version) build \(build)")
}

do {
    try verify()
} catch {
    print("Update verification failed · \(error)")
    exit(1)
}
