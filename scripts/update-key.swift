// The key that signs updates, and update.json itself. Used by setup-updates.sh and the release workflow.
//   swift scripts/update-key.swift new                 make the key once, keep it in the login Keychain, print the public half
//   swift scripts/update-key.swift private             print the private half (only ever piped into `gh secret set`)
//   swift scripts/update-key.swift feed <version> <Keepwise.zip> <notes.md> <update.json>
//       writes update.json, signed with $UPDATE_SIGNING_KEY
import CryptoKit
import Foundation
import Security

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "Keepwise.update-signing", kSecAttrAccount: "ed25519"]

func stored() -> Curve25519.Signing.PrivateKey? {
    var out: CFTypeRef?
    let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &out)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let d = out as? Data, let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: d) else { fail("The signing key in the Keychain could not be read.") }
    return k
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "new":
    let key = stored() ?? {
        let k = Curve25519.Signing.PrivateKey()
        let add = item.merging([kSecValueData: k.rawRepresentation, kSecAttrLabel: "Keepwise update signing key"]) { a, _ in a }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { fail("The signing key could not be saved in the Keychain.") }
        return k
    }()
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "private":
    guard isatty(1) == 0 else { fail("This prints the private key: pipe it into `gh secret set`, never onto the screen.") }
    guard let k = stored() else { fail("There is no signing key yet. Run scripts/setup-updates.sh.") }
    print(k.rawRepresentation.base64EncodedString(), terminator: "")
case "feed" where args.count == 5:
    guard let zip = FileManager.default.contents(atPath: args[2]) else { fail("no \(args[2])") }
    let notes = (try? String(contentsOfFile: args[3], encoding: .utf8)) ?? ""
    let update: [String: Any] = ["version": args[1], "minimumSystem": "15.0", "size": zip.count,
                                 "sha256": SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined(),
                                 "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines)]
    let body = try JSONSerialization.data(withJSONObject: update, options: [.sortedKeys])
    var envelope = ["update": body.base64EncodedString()]
    let source = (try? String(contentsOfFile: "Sources/KeepwiseCore/UpdateKey.swift", encoding: .utf8)) ?? ""
    let signs = !source.contains("trusted: [String] = []")
    if signs {
        // Installed copies refuse a feed they can't verify, so never publish one.
        let secret = (ProcessInfo.processInfo.environment["UPDATE_SIGNING_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: secret), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("UPDATE_SIGNING_KEY is missing or not a key.") }
        guard source.contains("\"\(key.publicKey.rawRepresentation.base64EncodedString())\"") else { fail("UPDATE_SIGNING_KEY does not match UpdateKey.swift.") }
        envelope["signature"] = try key.signature(for: body).base64EncodedString()
    }
    try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]).write(to: URL(fileURLWithPath: args[4]))
    print("wrote \(args[4]) for \(args[1])\(signs ? ", signed" : " (unsigned: run scripts/setup-updates.sh for automatic installs)")")
default:
    fail("usage: update-key.swift new | private | feed <version> <zip> <notes.md> <update.json>")
}
