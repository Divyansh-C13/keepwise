import Foundation
import KeepwiseCore

func ecosystemChecks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("keepwise-eco-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    // 1. Safe move destination validation rejects dangerous system/user roots and accepts dedicated folders.
    let home = URL(fileURLWithPath: NSHomeDirectory())
    check(LibraryActions.destinationRejectionReason(URL(fileURLWithPath: "/")) != nil)
    check(LibraryActions.destinationRejectionReason(home) != nil)
    check(LibraryActions.destinationRejectionReason(home.appendingPathComponent(".Trash")) != nil)
    check(LibraryActions.destinationRejectionReason(home.appendingPathComponent(".Trash/sub")) != nil)
    check(LibraryActions.destinationRejectionReason(home.appendingPathComponent("Library")) != nil)
    check(LibraryActions.destinationRejectionReason(home.appendingPathComponent("Library/Application Support/Keepwise")) != nil)
    check(LibraryActions.destinationRejectionReason(URL(fileURLWithPath: "/System")) != nil)
    check(LibraryActions.destinationRejectionReason(URL(fileURLWithPath: "/Applications")) != nil)
    check(LibraryActions.destinationRejectionReason(URL(fileURLWithPath: "/Library")) != nil)
    check(LibraryActions.destinationRejectionReason(URL(fileURLWithPath: "/Volumes")) != nil)

    let safeDest = root.appendingPathComponent("SetAside", isDirectory: true)
    check(LibraryActions.destinationRejectionReason(safeDest) == nil)
    check(LibraryActions.destinationRejectionReason(URL(fileURLWithPath: "/Volumes/MyBackupDrive/Keepwise-Review")) == nil)

    // moveFiles itself enforces destinationRejectionReason before creating directories or moving.
    let db = try Database(url: root.appendingPathComponent("test.sqlite"))
    let srcFile = root.appendingPathComponent("a.jpg")
    try Data("hello".utf8).write(to: srcFile)
    var rec = MediaRecord(file: srcFile, kind: .photo, digest: "abc", size: 5)
    rec.userVerdict = .junk
    try db.upsert(rec, featurePrint: nil)
    var threwDangerousDest = false
    do {
        _ = try LibraryActions.moveFiles(paths: [srcFile.path], to: home.appendingPathComponent(".Trash"), db: db)
    } catch {
        threwDangerousDest = true
    }
    check(threwDangerousDest)
    check(fm.fileExists(atPath: srcFile.path))

    // 2. MoveApprovalStore enforces single-use, exact-destination, exact-paths, burning on mismatch, and TTL expiration.
    let store = LibraryActions.MoveApprovalStore(ttl: 60)
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    // Wrong destination rejected and burns the single-use token.
    let badDestToken = store.issue(paths: [srcFile.path], requestedPaths: [srcFile.path], verdict: nil,
                                   destination: safeDest, includeProtected: false, now: t0)
    check(store.consume(token: badDestToken, destination: root.appendingPathComponent("Other"), includeProtected: false,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(5)) == nil)
    check(store.consume(token: badDestToken, destination: safeDest, includeProtected: false,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(6)) == nil)
    // Flipping includeProtected rejected and burns the token.
    let badProtToken = store.issue(paths: [srcFile.path], requestedPaths: [srcFile.path], verdict: nil,
                                   destination: safeDest, includeProtected: false, now: t0)
    check(store.consume(token: badProtToken, destination: safeDest, includeProtected: true,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(5)) == nil)
    check(store.consume(token: badProtToken, destination: safeDest, includeProtected: false,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(6)) == nil)
    // Adding an unpreviewed path rejected and burns the token.
    let badPathToken = store.issue(paths: [srcFile.path], requestedPaths: [srcFile.path], verdict: nil,
                                   destination: safeDest, includeProtected: false, now: t0)
    check(store.consume(token: badPathToken, destination: safeDest, includeProtected: false,
                        requestedPaths: [srcFile.path, root.appendingPathComponent("extra.jpg").path], now: t0.addingTimeInterval(5)) == nil)
    check(store.consume(token: badPathToken, destination: safeDest, includeProtected: false,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(6)) == nil)
    // Exact match succeeds and returns normalized approved paths.
    let token = store.issue(paths: [srcFile.path], requestedPaths: [srcFile.path], verdict: nil,
                            destination: safeDest, includeProtected: false, now: t0)
    let approved = store.consume(token: token, destination: safeDest, includeProtected: false,
                                 requestedPaths: [srcFile.path], now: t0.addingTimeInterval(10))
    check(approved == [Keepwise.canonicalPath(srcFile.path)])
    // Replay rejected (single-use).
    check(store.consume(token: token, destination: safeDest, includeProtected: false,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(11)) == nil)
    // Expired token rejected.
    let expToken = store.issue(paths: [srcFile.path], destination: safeDest, includeProtected: false, now: t0)
    check(store.consume(token: expToken, destination: safeDest, includeProtected: false,
                        requestedPaths: [srcFile.path], now: t0.addingTimeInterval(61)) == nil)

    // 2b. Keepwise.canonicalPath resolves /tmp vs /private/tmp consistently for both existing and new paths.
    let tmpDir = URL(fileURLWithPath: "/tmp/keepwise-canon-\(UUID().uuidString)")
    try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmpDir) }
    let existingViaTmp = tmpDir.appendingPathComponent("x.jpg")
    try Data("x".utf8).write(to: existingViaTmp)
    let canonA = Keepwise.canonicalPath(existingViaTmp.path)
    let canonB = Keepwise.canonicalPath("/private" + existingViaTmp.path)
    check(canonA == canonB)
    let nonExistentA = Keepwise.canonicalPath(tmpDir.appendingPathComponent("future.csv").path)
    let nonExistentB = Keepwise.canonicalPath("/private" + tmpDir.appendingPathComponent("future.csv").path)
    check(nonExistentA == nonExistentB)

    // 3. Folder prefix collision immunity (search_media / FolderScope.condition): /Photos must NOT match /PhotosBackup.
    let photosDir = root.appendingPathComponent("Photos", isDirectory: true)
    let backupDir = root.appendingPathComponent("PhotosBackup", isDirectory: true)
    try fm.createDirectory(at: photosDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
    let r1 = MediaRecord(file: photosDir.appendingPathComponent("one.jpg"), kind: .photo, digest: "s1", size: 10)
    let r2 = MediaRecord(file: backupDir.appendingPathComponent("two.jpg"), kind: .photo, digest: "s2", size: 10)
    try db.upsert(r1, featurePrint: nil)
    try db.upsert(r2, featurePrint: nil)
    let (fClause, fArgs) = FolderScope.condition(photosDir.path)
    let matched = try db.query("SELECT path FROM media WHERE \(fClause)", fArgs).compactMap { $0["path"] as? String }
    check(matched == [r1.path])

    // 4. Bundled face model lookup fallback (Application Support preferred, Bundle Resources fallback).
    let fakeSupport = root.appendingPathComponent("support-models", isDirectory: true)
    let fakeBundle = root.appendingPathComponent("bundle-models", isDirectory: true)
    try fm.createDirectory(at: fakeSupport, withIntermediateDirectories: true)
    try fm.createDirectory(at: fakeBundle, withIntermediateDirectories: true)
    let bundledPkg = fakeBundle.appendingPathComponent("w600k_r50.mlpackage", isDirectory: true)
    try fm.createDirectory(at: bundledPkg, withIntermediateDirectories: true)
    let dirs = FaceEmbedder.modelSearchDirectories(supportDir: fakeSupport, bundleDir: fakeBundle)
    let foundBundled = FaceEmbedder.locateModel("w600k_r50", in: dirs)
    check(foundBundled.compiled == nil)
    check(foundBundled.package?.path == bundledPkg.path)
    // Once compiled into Application Support, Support wins.
    let supportCompiled = fakeSupport.appendingPathComponent("w600k_r50.mlmodelc", isDirectory: true)
    try fm.createDirectory(at: supportCompiled, withIntermediateDirectories: true)
    let foundCompiled = FaceEmbedder.locateModel("w600k_r50", in: dirs)
    check(foundCompiled.compiled?.path == supportCompiled.path)
}
