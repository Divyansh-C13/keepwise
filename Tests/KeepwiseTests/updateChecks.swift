import CryptoKit
import Foundation
import KeepwiseCore

/// Updating replaces the app people run, so every refusal is checked, not only the way it should go.
func runUpdateChecks() throws {
    func v(_ s: String) -> AppVersion { AppVersion(s)! }
    check(v("0.10.0") > v("0.9.9") && v("v1.0") == v("1.0.0") && !(v("0.1.0") > v("0.1.0-local")))
    check(v("0.1.0-local").isLocalBuild && !v("0.1.0").isLocalBuild)
    check(AppVersion("") == nil && AppVersion("1..2") == nil && AppVersion("../../evil") == nil && AppVersion("1.x") == nil)

    let key = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey()
    let trusted = [key.publicKey.rawRepresentation.base64EncodedString()]
    func feed(_ u: AppUpdate, by k: Curve25519.Signing.PrivateKey?) throws -> Data {
        let body = try JSONEncoder().encode(u)
        var e = ["update": body.base64EncodedString()]
        if let k { e["signature"] = try k.signature(for: body).base64EncodedString() }
        return try JSONSerialization.data(withJSONObject: e)
    }
    func problem(_ work: () throws -> Void) -> AppUpdate.Problem? { do { try work(); return nil } catch { return error as? AppUpdate.Problem } }

    try withScratchFolder { root in
        let fm = FileManager.default
        /// A tiny signed app with a working command-line tool inside.
        func app(_ version: String, at name: String, id: String = "test.keepwise", tool: String = "exit 0") throws -> URL {
            let url = root.appendingPathComponent(name)
            for d in ["Contents/MacOS", "Contents/Helpers"] { try fm.createDirectory(at: url.appendingPathComponent(d), withIntermediateDirectories: true) }
            try fm.copyItem(atPath: "/usr/bin/true", toPath: url.appendingPathComponent("Contents/MacOS/App").path)
            let helper = url.appendingPathComponent("Contents/Helpers/keepwise")
            try Data("#!/bin/sh\n\(tool)\n".utf8).write(to: helper)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "App", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
            check(run("/usr/bin/codesign", "--force", "--deep", "--sign", "-", url.path))
            return url
        }
        func run(_ tool: String, _ args: String...) -> Bool {
            let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
            p.standardError = FileHandle.nullDevice
            return (try? p.run()) != nil && { p.waitUntilExit(); return p.terminationStatus == 0 }()
        }
        func pack(_ app: URL) throws -> (URL, AppUpdate) {
            let zip = root.appendingPathComponent(UUID().uuidString + ".zip")
            check(run("/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app.path, zip.path))
            let d = try Data(contentsOf: zip)
            let hash = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
            return (zip, AppUpdate(version: "0.3.0", minimumSystem: "15.0", size: Int64(d.count), sha256: hash, notes: "- New"))
        }
        func room() throws -> URL {
            let u = root.appendingPathComponent(UUID().uuidString); try fm.createDirectory(at: u, withIntermediateDirectories: true); return u
        }

        let old = try app("0.2.0", at: "Installed.app")
        let (zip, update) = try pack(app("0.3.0", at: "new/Keepwise.app"))

        // The feed
        let read = try AppUpdate.read(feed(update, by: key), trusting: trusted)
        check(read.verified && read.update == update && update.isNewer(than: v("0.2.0")) && !update.isNewer(than: v("0.3.0")) && update.runsOnThisMac)
        check(update.download.absoluteString == "https://github.com/Divyansh-C13/keepwise/releases/download/v0.3.0/Keepwise.zip")
        check(problem { _ = try AppUpdate.read(feed(update, by: other), trusting: trusted) } == .notGenuine)
        check(problem { _ = try AppUpdate.read(feed(update, by: nil), trusting: trusted) } == .notGenuine)
        check(try !AppUpdate.read(feed(update, by: nil), trusting: []).verified)   // told about, never installed
        var e = try JSONSerialization.jsonObject(with: feed(update, by: key)) as! [String: String]
        var forged = update; forged.version = "9.0.0"
        e["update"] = try JSONEncoder().encode(forged).base64EncodedString()
        check(problem { _ = try AppUpdate.read(JSONSerialization.data(withJSONObject: e), trusting: trusted) } == .notGenuine)
        forged.version = "../9"
        check(problem { _ = try AppUpdate.read(feed(forged, by: key), trusting: trusted) } == .unreadable)
        check(problem { _ = try AppUpdate.read(Data("<html>".utf8), trusting: trusted) } == .unreadable)

        // The download
        var wrong = update; wrong.sha256 = String(repeating: "0", count: 64)
        check(try problem { _ = try UpdateInstaller.prepare(zip: zip, update: wrong, replacing: old, in: room()) } == .damaged)
        let (oldZip, oldInfo) = try pack(app("0.2.9", at: "older/Keepwise.app"))
        check(problem { _ = try UpdateInstaller.prepare(zip: oldZip, update: oldInfo, replacing: old, in: room()) } == .wrongApp)
        let (otherZip, otherInfo) = try pack(app("0.3.0", at: "other/Keepwise.app", id: "test.other"))
        check(problem { _ = try UpdateInstaller.prepare(zip: otherZip, update: otherInfo, replacing: old, in: room()) } == .wrongApp)
        let changed = try app("0.3.0", at: "changed/Keepwise.app")
        try Data("#!/bin/sh\nexit 0 # changed\n".utf8).write(to: changed.appendingPathComponent("Contents/Helpers/keepwise"))
        let (changedZip, changedInfo) = try pack(changed)
        check(problem { _ = try UpdateInstaller.prepare(zip: changedZip, update: changedInfo, replacing: old, in: room()) } == .notGenuine)
        let (brokenZip, brokenInfo) = try pack(app("0.3.0", at: "broken/Keepwise.app", tool: "exit 3"))
        check(problem { _ = try UpdateInstaller.prepare(zip: brokenZip, update: brokenInfo, replacing: old, in: room()) } == .cannotRun)

        // The swap
        func installed() -> String? { NSDictionary(contentsOf: old.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
        check(problem { try UpdateInstaller.install(root.appendingPathComponent("nothing.app"), over: old) } == .cannotReplace && installed() == "0.2.0")
        let fresh = try UpdateInstaller.prepare(zip: zip, update: update, replacing: old, in: UpdateInstaller.workspace(for: old))
        check(installed() == "0.2.0")   // nothing changes until the swap
        try UpdateInstaller.install(fresh, over: old)
        check(installed() == "0.3.0" && run("/usr/bin/codesign", "--verify", "--deep", "--strict", old.path))

        check(UpdateInstaller.obstacle(app: old, version: v("0.2.0")) == nil)
        check(UpdateInstaller.obstacle(app: old, version: v("0.2.0-local")) != nil)
        check(UpdateInstaller.obstacle(app: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/Keepwise.app"), version: v("0.2.0")) != nil)
    }
}
