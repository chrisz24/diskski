// Verify the exact ZIP and metadata that will be mirrored for in-app updates.
import CryptoKit
import Foundation

struct Manifest: Decodable {
    let version, build, min_os: String
    let assets: [Asset]
    struct Asset: Decodable {
        let name, sha256, kind, ed_signature: String
        let size: Int
    }
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: dir.appendingPathComponent("update.json")))
let info = try Data(contentsOf: dir.appendingPathComponent("Diskski.app/Contents/Info.plist"))
guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
      plist["CFBundleShortVersionString"] as? String == manifest.version,
      plist["CFBundleVersion"] as? String == manifest.build,
      plist["LSMinimumSystemVersion"] as? String == manifest.min_os,
      plist["SUFeedURL"] as? String == "https://updates.chrisziko.net/diskski/appcast.xml",
      let key = plist["SUPublicEDKey"] as? String, let rawKey = Data(base64Encoded: key),
      let asset = manifest.assets.first(where: { $0.kind == "sparkle" }),
      asset.name == "Diskski-\(manifest.version).zip",
      let signature = Data(base64Encoded: asset.ed_signature) else {
    throw NSError(domain: "Inconsistent update metadata", code: 1)
}
let archive = try Data(contentsOf: dir.appendingPathComponent(asset.name))
let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
guard archive.count == asset.size,
      SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == asset.sha256,
      publicKey.isValidSignature(signature, for: archive) else {
    throw NSError(domain: "Update archive verification failed", code: 2)
}
print("Verified Diskski \(manifest.version) build \(manifest.build), SHA-256 and EdDSA signature")
