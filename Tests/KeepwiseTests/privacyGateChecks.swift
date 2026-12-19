import Foundation
import KeepwiseCore

private final class PGBox: @unchecked Sendable { var rec: MediaRecord? }

private func processed(_ url: URL) -> MediaRecord {
    let sem = DispatchSemaphore(value: 0), box = PGBox()
    Task.detached { box.rec = await LocalPipeline.process(url).0; sem.signal() }
    sem.wait()
    return box.rec!
}

/// A fake home folder with every kind of secret that leaked on 15 Dec, plus look-alikes that must still be sendable.
/// All values are made up.
func privacyGateChecks() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("ps-fakehome-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: home) }
    func put(_ rel: String, _ text: String) -> URL {
        let u = home.appendingPathComponent(rel)
        try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: u)
        return u
    }
    let fakeKey = "aGVsbG8gdGhpcyBpcyBub3QgYSByZWFsIGtleSBqdXN0IGEgdGVzdA9xQzRrTm1="
    let secrets: [URL] = [
        put(".bash_history", "ls\ncd /tmp\nmysql -u root -pHunter2xyz\n"),
        put("notes/.python_history", "import os\n"),
        put("wireguard/config/wg0.conf", "[Interface]\nPrivateKey = \(fakeKey)\nAddress = 10.0.0.1/24\n"),
        put("wireguard/config/peer1/privatekey-peer1", fakeKey + "\n"),
        put("wireguard/config/peer1/peer1.conf", "[Interface]\nAddress = 10.0.0.2\n"),
        put("ubuntu/wgcf-account.toml", "device_id = 'abc'\n"),
        put("nodered/flows_cred.json", "{\"$\":\"0123456789abcdef\"}"),
        put("nodered/.flows_cred.json.backup", "{}"),
        put("Downloads/bitwarden_export_20220618154718.json", "{\"encrypted\": false, \"items\": []}"),
        put("Downloads/vault.json", "{\"items\":[{\"login\":{\"username\":\"a\",\"password\":\"Sup3rS3cret!\"}}]}"),
        put("Documents/github-recovery-codes.txt", "1a2b3-4c5d6\n7e8f9-0a1b2\n"),
        put("Documents/discord_backup_codes.txt", "abcd-efgh\n"),
        put("Documents/personal_access_token.txt", "ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef0123\n"),
        put("projects/kite_access_token.json", "{\"t\":1}"),
        put("notes/router.md", "# Router\nadmin password: Tr1cky-Pass9\n"),
        put("notes/plain.txt", "my aws key AKIAABCDEFGHIJKLMNOP is here\n"),
        put("misc/key_file.key", fakeKey),
        put("phones/Redmi/Contacts/12345.jpg", "not really a jpeg"),
        put("phones/Redmi/Contacts/contacts.xml", "<contacts/>"),
        put("phones/Redmi/Calendar/events.xml", "<events/>"),
        put("vpn/openvpn.conf", "client\n<key>\n-----BEGIN PRIVATE KEY-----\nMIIfake\n-----END PRIVATE KEY-----\n</key>\n"),
    ]
    for u in secrets {
        let r = processed(u)
        if r.sensitive != true { print("NOT PRIVATE: \(u.lastPathComponent)") }
        check(r.sensitive == true)
        check(!AIPipeline.eligibleForCheck(r, recheck: true))
        check((r.content?.excerpt ?? "").isEmpty)
    }

    // Look-alikes: prose that may go to the AI.
    let controls: [URL] = [
        put("notes/README.md", "# Holiday plan\nWe pass through Jaipur. Password manager talk tomorrow.\n"),
        put("notes/recipe.txt", "Mix 2 cups flour.\nThe password field is on the left of the form.\n"),
    ]
    for u in controls {
        let r = processed(u)
        if r.sensitive == true || !AIPipeline.eligibleForCheck(r, recheck: true) { print("WRONGLY BLOCKED: \(u.lastPathComponent) \(r.content?.sensitiveReason ?? "")") }
        check(r.sensitive != true)
        check(AIPipeline.eligibleForCheck(r, recheck: true))
    }
    // Code, config and data stay on this Mac (not private, just never sent).
    let compose = processed(put("docker/docker-compose.yml", "services:\n  db:\n    environment:\n      PASSWORD: ${DB_PASSWORD}\n"))
    if compose.sensitive == true { print("COMPOSE: \(compose.content?.sensitiveReason ?? "")") }
    check(compose.sensitive != true)
    check(!AIPipeline.eligibleForCheck(compose, recheck: true))
    check(FileClassifier.classify(name: "instrument_token.csv", path: "/x/instrument_token.csv").sensitive == nil)
    check(FileClassifier.classify(name: "Face2face.pptx", path: "/x/Face2face.pptx").sensitive == nil)
    check(FileClassifier.classify(name: "Contacts.pdf", path: "/x/Docs/Contacts.pdf").sensitive == nil)

    // Placeholders are not passwords.
    for t in ["password: ${DB_PASSWORD}", "password = changeme", "api_key: <your key here>", "password: ********", "token = os.getenv(\"T\")"] {
        if SecretScan.reason(in: t) != nil { print("FALSE SECRET: \(t)") }
        check(SecretScan.reason(in: t) == nil)
    }
    // Photo text.
    check(SecretScan.photoReason(ocr: "WiFi\nPassword: GuestNet2024") != nil)
    check(SecretScan.photoReason(ocr: "Card 4111 1111 1111 1111 exp 12/29") != nil)
    check(SecretScan.photoReason(ocr: "Happy birthday Mom! 2024") == nil)
    check(SecretScan.photoReason(ocr: "Order 1234 5678 9012 3456 shipped") == nil || SecretScan.luhnForTests("1234567890123456"))

    // Rows indexed before these rules existed are blocked at send time, without a rescan.
    var old = processed(put("old/notes.md", "nothing secret"))
    check(AIPipeline.eligibleForCheck(old, recheck: true))
    old.filename = ".zsh_history"; old.path = home.appendingPathComponent("old/.zsh_history").path
    check(!AIPipeline.eligibleForCheck(old, recheck: true))
    var oldNote = processed(put("old/n2.md", "hello"))
    var c = oldNote.content ?? FileContent(); c.excerpt = "db password: R3al-Secret99"; oldNote.content = c
    check(!AIPipeline.eligibleForCheck(oldNote, recheck: true))
}
