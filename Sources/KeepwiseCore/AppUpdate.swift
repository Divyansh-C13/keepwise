import CryptoKit
import Foundation
import Security

/// "0.2.0", "v0.2.0" or "0.2.0-local": only the numbers count when comparing.
package struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    package let parts: [Int]
    package let isLocalBuild: Bool

    package init?(_ text: String) {
        let t = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let numbers = t.prefix { $0 != "-" && $0 != "+" }.split(separator: ".", omittingEmptySubsequences: false)
        let parsed = numbers.compactMap { $0.allSatisfy(\.isASCII) ? Int($0) : nil }
        guard !parsed.isEmpty, parsed.count == numbers.count, parsed.allSatisfy({ $0 >= 0 }) else { return nil }
        parts = parsed
        isLocalBuild = t.hasSuffix("-local")
    }

    package static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }
    package static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
    package var description: String { parts.map(String.init).joined(separator: ".") }
}

/// What a release says about itself, published next to its Keepwise.zip as update.json.
package struct AppUpdate: Codable, Sendable, Equatable {
    package var version: String
    package var minimumSystem: String
    package var size: Int64
    package var sha256: String
    package var notes: String

    package init(version: String, minimumSystem: String, size: Int64, sha256: String, notes: String) {
        self.version = version; self.minimumSystem = minimumSystem; self.size = size; self.sha256 = sha256; self.notes = notes
    }

    package static let repository = "https://github.com/Divyansh-C13/keepwise"
    /// Always the newest full release, straight from GitHub's file servers.
    package static let feed = URL(string: repository + "/releases/latest/download/update.json")!
    package static let releasesPage = URL(string: repository + "/releases/latest")!
    /// Worked out here, never read from the feed.
    package var download: URL { URL(string: "\(Self.repository)/releases/download/v\(version)/Keepwise.zip")! }

    package enum Problem: LocalizedError, Equatable {
        case unreadable, notGenuine, damaged, wrongApp, cannotRun, cannotReplace
        package var errorDescription: String? {
            switch self {
            case .unreadable: "The update information could not be read."
            case .notGenuine: "The update could not be verified as coming from Keepwise, so it was not installed."
            case .damaged: "The download was incomplete or changed on the way, so it was not installed."
            case .wrongApp: "The download was not the expected version of Keepwise, so it was not installed."
            case .cannotRun: "The new version did not start on this Mac, so it was not installed."
            case .cannotReplace: "Keepwise could not replace itself in its folder. Nothing was changed."
            }
        }
    }

    /// The signature covers the exact bytes of `update`.
    private struct Envelope: Codable { var update: Data, signature: Data? }

    /// Reads update.json. With trusted keys, anything unsigned or signed by another key is refused.
    package static func read(_ data: Data, trusting keys: [String]) throws -> (update: AppUpdate, verified: Bool) {
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data),
              let update = try? JSONDecoder().decode(AppUpdate.self, from: e.update),
              let v = AppVersion(update.version), v.description == update.version,
              AppVersion(update.minimumSystem) != nil, (1...1_000_000_000).contains(update.size) else { throw Problem.unreadable }
        guard !keys.isEmpty else { return (update, false) }
        let genuine = keys.contains { key in
            guard let raw = Data(base64Encoded: key), let k = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
                  let s = e.signature else { return false }
            return k.isValidSignature(s, for: e.update)
        }
        guard genuine else { throw Problem.notGenuine }
        return (update, true)
    }

    package func isNewer(than current: AppVersion) -> Bool { AppVersion(version).map { $0 > current } ?? false }

    package var runsOnThisMac: Bool {
        let o = ProcessInfo.processInfo.operatingSystemVersion
        guard let have = AppVersion("\(o.majorVersion).\(o.minorVersion).\(o.patchVersion)"), let need = AppVersion(minimumSystem) else { return false }
        return need <= have
    }
}

/// Unpacks, checks and swaps in a downloaded update. Nothing in the installed app is touched until `install`.
package enum UpdateInstaller {
    /// Why this copy can't replace itself, in words for the person using it. Nil: it can.
    package static func obstacle(app: URL, version: AppVersion) -> String? {
        if app.pathExtension != "app" || version.isLocalBuild { return "This copy was built on this Mac, so it isn’t replaced automatically." }
        if app.path.contains("/AppTranslocation/") { return "Move Keepwise to your Applications folder and open it from there to get updates automatically." }
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: app.path), fm.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            return "This account can’t change the folder Keepwise is in, so the update has to be installed by hand."
        }
        return nil
    }

    /// A private folder on the same disk as the app, so that the swap is one instant step.
    package static func workspace(for app: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    }

    /// Checks the download against the signed information and returns the new app, ready to swap in.
    package static func prepare(zip: URL, update: AppUpdate, replacing app: URL, in folder: URL) throws -> URL {
        guard try digest(of: zip) == (update.size, update.sha256.lowercased()) else { throw AppUpdate.Problem.damaged }
        let out = folder.appendingPathComponent("unpacked", isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path], seconds: 120) else { throw AppUpdate.Problem.damaged }
        let fresh = out.appendingPathComponent("Keepwise.app", isDirectory: true)
        guard let new = info(fresh), let old = info(app), new["CFBundleIdentifier"] as? String == old["CFBundleIdentifier"] as? String,
              new["CFBundleShortVersionString"] as? String == update.version else { throw AppUpdate.Problem.wrongApp }
        guard signatureHolds(fresh), team(of: app).map({ $0 == team(of: fresh) }) ?? true else { throw AppUpdate.Problem.notGenuine }
        let tool = fresh.appendingPathComponent("Contents/Helpers/keepwise").path
        guard run(tool, ["help"], seconds: 30, environment: ["HOME": folder.path, "KEEPWISE_DB": folder.appendingPathComponent("try.sqlite").path]) else {
            throw AppUpdate.Problem.cannotRun
        }
        return fresh
    }

    /// Swaps the apps in one step. If anything goes wrong the old one stays as it was.
    package static func install(_ fresh: URL, over app: URL) throws {
        do { _ = try FileManager.default.replaceItemAt(app, withItemAt: fresh, options: .usingNewMetadataOnly) } catch { throw AppUpdate.Problem.cannotReplace }
    }

    private static func digest(of file: URL) throws -> (Int64, String) {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hash = SHA256(), size: Int64 = 0
        while let part = try h.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part); size += Int64(part.count) }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Read from disk each time: `Bundle` would answer from its cache.
    private static func info(_ app: URL) -> [String: Any]? {
        (try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    private static func code(_ app: URL) -> SecStaticCode? {
        var c: SecStaticCode?
        return SecStaticCodeCreateWithPath(app as CFURL, [], &c) == errSecSuccess ? c : nil
    }

    private static func signatureHolds(_ app: URL) -> Bool {
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return code(app).map { SecStaticCodeCheckValidity($0, flags, nil) == errSecSuccess } ?? false
    }

    /// Once Keepwise is signed by an Apple developer team, only that team can update it.
    private static func team(of app: URL) -> String? {
        var d: CFDictionary?
        guard let c = code(app), SecCodeCopySigningInformation(c, SecCSFlags(rawValue: kSecCSSigningInformation), &d) == errSecSuccess else { return nil }
        return (d as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func run(_ tool: String, _ arguments: [String], seconds: Double, environment: [String: String]? = nil) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments
        if let environment { p.environment = environment }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return false }
        if done.wait(timeout: .now() + seconds) == .timedOut { p.terminate(); return false }
        return p.terminationStatus == 0
    }
}
