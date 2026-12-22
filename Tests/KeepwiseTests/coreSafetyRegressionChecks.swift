import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SQLite3
import Darwin
import KeepwiseCore

private final class AsyncBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

private func runAsync<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
    let sem = DispatchSemaphore(value: 0)
    let box = AsyncBox<T>()
    Task.detached {
        do { box.result = .success(try await work()) }
        catch { box.result = .failure(error) }
        sem.signal()
    }
    sem.wait()
    return try box.result!.get()
}

private func makeJPEGWithMetadata(at url: URL) throws {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        fatalError("CGContext creation failed")
    }
    ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        fatalError("CGImageDestination creation failed")
    }
    let meta = CGImageMetadataCreateMutable()
    _ = CGImageMetadataSetValueWithPath(meta, nil, "xmp:CreatorTool" as CFString, "SecretXmpTool" as CFString)
    let props: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Apple",
            kCGImagePropertyTIFFModel: "iPhone 16 Pro",
        ],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:05:01 10:20:30",
            kCGImagePropertyExifUserComment: "Secret EXIF note",
        ],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 30.2672,
            kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 97.7431,
            kCGImagePropertyGPSLongitudeRef: "W",
        ],
        kCGImagePropertyIPTCDictionary: [
            kCGImagePropertyIPTCObjectName: "Secret IPTC Title",
        ],
        kCGImageDestinationMergeMetadata: true,
    ]
    CGImageDestinationAddImageAndMetadata(dest, img, meta, props as CFDictionary)
    check(CGImageDestinationFinalize(dest))
}

// MARK: 1. SharePrivacy

func sharePrivacyChecks() throws {
    try withScratchFolder { root in
        let fm = FileManager.default
        let photoURL = root.appendingPathComponent("beach.jpg")
        try makeJPEGWithMetadata(at: photoURL)
        let digest = Hashing.fullSHA256(photoURL)!
        let size = ((try fm.attributesOfItem(atPath: photoURL.path))[.size] as? NSNumber)?.int64Value ?? 0

        // Verify source JPEG actually contains GPS, EXIF, IPTC, TIFF, and XMP before stripping.
        let srcSource = CGImageSourceCreateWithURL(photoURL as CFURL, nil)!
        let srcProps = CGImageSourceCopyPropertiesAtIndex(srcSource, 0, nil) as! [CFString: Any]
        check(srcProps[kCGImagePropertyGPSDictionary] != nil)
        check(srcProps[kCGImagePropertyExifDictionary] != nil)
        check(srcProps[kCGImagePropertyIPTCDictionary] != nil)
        check(srcProps[kCGImagePropertyTIFFDictionary] != nil)

        var ok = MediaRecord(file: photoURL, kind: .photo, digest: digest, size: size)
        ok.userVerdict = .keep
        ok.gps = GPSInfo(latitude: -33.8688, longitude: 151.2093, altitude: nil, source: "exif")
        ok.place = PlaceInfo(name: "123 Secret St", locality: "Sydney", adminArea: "NSW", country: "Australia", formatted: "-malicious formula")
        ok.takeout = TakeoutInfo(people: ["RawTakeoutName", "ConfirmedPerson"])
        ok.userPeople = ["ConfirmedPerson", "@atPerson"]
        ok.rejectedPeople = ["RawTakeoutName"]
        var ai = AIResult()
        var desc = DescriptionResult()
        desc.title = "=CMD('calc')"
        desc.description = "+1+1"
        desc.tags = ["=tag", "safe"]
        ai.description = desc
        ok.ai = ai

        var sensitive = ok; sensitive.sensitive = true
        var unit = ok; unit.unit = "package"
        var moved = ok; moved.movedTo = "/aside/beach.jpg"
        var missing = ok; missing.missing = true
        var cloud = ok; cloud.sha256 = "cloud:abc123"
        var dataless = ok; var fc = FileContent(); fc.dataless = true; dataless.content = fc
        let linkURL = root.appendingPathComponent("link.jpg")
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: photoURL)
        let symRec = MediaRecord(file: linkURL, kind: .photo, digest: digest, size: size)

        check(SharePrivacy.eligible(ok))
        check(!SharePrivacy.eligible(sensitive))
        check(!SharePrivacy.eligible(unit))
        check(!SharePrivacy.eligible(moved))
        check(!SharePrivacy.eligible(missing))
        check(!SharePrivacy.eligible(cloud))
        check(!SharePrivacy.eligible(dataless))
        check(!SharePrivacy.eligible(symRec))

        // Redacted CSV omits private/unit/cloud records and strips filenames/GPS/people/titles.
        let redacted = SharePrivacy.csv([ok, sensitive, unit, cloud, symRec], includeDetails: false)
        let redactedLines = redacted.split(separator: "\n")
        check(redactedLines.count == 2)
        check(redactedLines[0] == "kind,verdict,size_bytes")
        check(redactedLines[1] == "photo,keep,\(size)")
        check(!redacted.contains("beach.jpg") && !redacted.contains("ConfirmedPerson"))

        // Detailed CSV excludes sensitive by default, uses confirmed r.people (not rejected takeout people),
        // and escapes leading formula triggers (=, +, -, @) while keeping negative GPS numbers intact.
        let detailed = SharePrivacy.csv([ok, sensitive], includeDetails: true)
        check(detailed.split(separator: "\n").count == 2)
        check(detailed.contains("\"'=CMD('calc')\""))
        check(detailed.contains("\"'+1+1\""))
        check(detailed.contains("\"'-malicious formula\""))
        check(detailed.contains("\"'=tag; safe\""))
        check(detailed.contains("ConfirmedPerson"))
        check(!detailed.contains("RawTakeoutName"))
        check(detailed.contains("\"-33.8688\""))

        // The app's spreadsheet: plain words, no private files, and folders or places only when asked for.
        let sheet = SharePrivacy.spreadsheet([ok, sensitive, unit], includeDetails: false) { $0 == .keep ? "Keep" : "Other" }
        let sheetLines = sheet.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        check(sheetLines.count == 2 && sheetLines[0].hasSuffix("Name,Type,Date,Size (bytes),Your choice,Suggestion"))
        check(sheetLines[1].contains("beach.jpg") && sheetLines[1].contains("\"Keep\""))
        check(!sheet.contains("ConfirmedPerson") && !sheet.contains("-33.8688") && !sheet.contains(root.path))
        let full = SharePrivacy.spreadsheet([ok], includeDetails: true) { _ in "Keep" }
        check(full.contains("\"'=CMD('calc')\"") && full.contains("ConfirmedPerson") && full.contains(",-33.8688,"))
        let columns = full.components(separatedBy: "\r\n")[0].components(separatedBy: ",").count
        check(columns == 16)

        // LibraryActions.csv(includePrivate: true) opts into including sensitive records.
        check(LibraryActions.csv([ok, sensitive]).split(separator: "\n").count == 2)
        check(LibraryActions.csv([ok, sensitive], includePrivate: true).split(separator: "\n").count == 3)

        // Formula escaping on @ leading cell.
        var atRec = ok
        atRec.takeout = nil
        atRec.userPeople = ["@formula"]
        atRec.rejectedPeople = nil
        check(LibraryActions.csv([atRec]).contains("\"'@formula\""))

        // writePhoto strips GPS, EXIF, IPTC, TIFF, and XMP.
        let strippedURL = root.appendingPathComponent("stripped.jpg")
        try SharePrivacy.writePhoto(ok, to: strippedURL)
        let outSource = CGImageSourceCreateWithURL(strippedURL as CFURL, nil)!
        let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as! [CFString: Any]
        check(outProps[kCGImagePropertyGPSDictionary] == nil)
        // ImageIO always writes pixel dimensions/colour space; only identifying fields must be gone.
        let outExif = outProps[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        check(outExif[kCGImagePropertyExifDateTimeOriginal] == nil && outExif[kCGImagePropertyExifUserComment] == nil)
        check(outProps[kCGImagePropertyIPTCDictionary] == nil)
        let outTIFF = outProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        check(outTIFF[kCGImagePropertyTIFFMake] == nil && outTIFF[kCGImagePropertyTIFFModel] == nil)
        let rawOutBytes = try Data(contentsOf: strippedURL)
        let rawOutStr = String(decoding: rawOutBytes, as: UTF8.self)
        check(!rawOutStr.contains("SecretXmpTool") && !rawOutStr.contains("Secret EXIF") && !rawOutStr.contains("Secret IPTC"))

        // writePhoto rejects sensitive, video, unit, symlink, cloud, and modified-on-disk files.
        var video = ok; video.kind = .video
        for bad in [sensitive, video, unit, symRec, cloud] {
            let out = root.appendingPathComponent(UUID().uuidString + ".jpg")
            check((try? SharePrivacy.writePhoto(bad, to: out)) == nil)
            check(!fm.fileExists(atPath: out.path))
        }
        try Data("tampered".utf8).write(to: photoURL)
        let afterTamper = root.appendingPathComponent("tampered.jpg")
        check((try? SharePrivacy.writePhoto(ok, to: afterTamper)) == nil)
        check(!fm.fileExists(atPath: afterTamper.path))
    }
}

// MARK: 2. AppConfig localOnly, lookupPlaces, requireNetwork & Geocoder opt-in

func configAndGeocoderChecks() throws {
    try withScratchFolder { root in
        let fm = FileManager.default
        let cfgURL = root.appendingPathComponent("config.json")
        AppConfig.urlOverride = cfgURL
        defer { AppConfig.urlOverride = nil }

        // Missing config.json: requireNetwork succeeds (default localOnly == false),
        // requirePlaceLookup fails (default lookupPlaces == false).
        try AppConfig.requireNetwork()
        var threwPlaceOff = false
        do { try AppConfig.requirePlaceLookup() }
        catch is AppConfig.PlaceLookupDisabled { threwPlaceOff = true }
        check(threwPlaceOff)

        // Corrupt config.json: load() preserves corrupt file + writes backup + fails closed (localOnly == true).
        let corruptPayload = Data("{not valid json".utf8)
        try corruptPayload.write(to: cfgURL)
        let loadedCorrupt = AppConfig.load()
        check(loadedCorrupt.localOnly == true)
        check(loadedCorrupt.lookupPlaces == false)
        check(try Data(contentsOf: cfgURL) == corruptPayload)
        let backups = try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("config.unreadable-") }
        check(backups.count == 1)

        var threwNetCorrupt = false
        do { try AppConfig.requireNetwork() } catch is AppConfig.NetworkDisabled { threwNetCorrupt = true }
        check(threwNetCorrupt)
        var threwPlaceCorrupt = false
        do { try AppConfig.requirePlaceLookup() } catch is AppConfig.NetworkDisabled { threwPlaceCorrupt = true }
        check(threwPlaceCorrupt)

        // Explicit localOnly = true blocks both network and place lookup even if lookupPlacesSetting = true.
        var localOnlyCfg = AppConfig()
        localOnlyCfg.localOnly = true
        localOnlyCfg.lookupPlacesSetting = true
        try localOnlyCfg.save()
        check(AppConfig.load().localOnly == true)
        check(AppConfig.load().lookupPlaces == false)
        check((try? AppConfig.requireNetwork()) == nil)
        check((try? AppConfig.requirePlaceLookup()) == nil)

        // Explicit localOnly = false, lookupPlaces = false: network OK, place lookup blocked.
        var noPlacesCfg = AppConfig()
        noPlacesCfg.localOnly = false
        noPlacesCfg.lookupPlaces = false
        try noPlacesCfg.save()
        try AppConfig.requireNetwork()
        check((try? AppConfig.requirePlaceLookup()) == nil)

        // PlaceResolver must return nil immediately without sleeping 1.2s when lookupPlaces is off.
        let dbURL = root.appendingPathComponent("geo.sqlite")
        let elapsed: TimeInterval = try runAsync {
            let db = try Database(url: dbURL)
            let resolver = PlaceResolver(db: db)
            resolver.minInterval = 1.2
            let start = Date()
            for i in 0..<5 {
                let res = await resolver.resolve(GPSInfo(latitude: 10.0 + Double(i), longitude: 20.0, altitude: nil, source: "exif"))
                check(res == nil)
            }
            check(resolver.isDisabled)
            return Date().timeIntervalSince(start)
        }
        check(elapsed < 0.5)

        // LocalPipeline.resolvePlaces throws when lookupPlaces is off.
        var threwResolveOff = false
        do {
            try runAsync {
                let db = try Database(url: dbURL)
                try await LocalPipeline(db: db).resolvePlaces()
            }
        } catch is AppConfig.PlaceLookupDisabled { threwResolveOff = true }
        check(threwResolveOff)

        // LocalPipeline.resolvePlaces excludes hidden subfolders when lookupPlaces = true.
        var placesOnCfg = AppConfig()
        placesOnCfg.localOnly = false
        placesOnCfg.lookupPlaces = true
        try placesOnCfg.save()
        try AppConfig.requirePlaceLookup()

        let scopeRoot = root.appendingPathComponent("Lib")
        let visibleFile = scopeRoot.appendingPathComponent("Visible/a.jpg")
        let hiddenDir = scopeRoot.appendingPathComponent("Hidden")
        let hiddenFile = hiddenDir.appendingPathComponent("b.jpg")
        let gpsVis = GPSInfo(latitude: 37.7749, longitude: -122.4194, altitude: nil, source: "exif")
        let gpsHid = GPSInfo(latitude: 40.7128, longitude: -74.0060, altitude: nil, source: "exif")
        do {
            let db = try Database(url: dbURL)
            try db.cachePlace(key: PlaceResolver.cacheKey(gpsVis),
                              PlaceInfo(locality: "San Francisco", adminArea: "CA", country: "USA", formatted: "San Francisco, CA, USA"))
            try db.cachePlace(key: PlaceResolver.cacheKey(gpsHid),
                              PlaceInfo(locality: "New York", adminArea: "NY", country: "USA", formatted: "New York, NY, USA"))
            var rVis = MediaRecord(file: visibleFile, kind: .photo, digest: "vis", size: 10); rVis.gps = gpsVis
            var rHid = MediaRecord(file: hiddenFile, kind: .photo, digest: "hid", size: 10); rHid.gps = gpsHid
            try db.upsert(rVis, featurePrint: nil)
            try db.upsert(rHid, featurePrint: nil)
        }
        let scopePath = scopeRoot.path, hiddenPath = hiddenDir.path
        try runAsync {
            let db = try Database(url: dbURL)
            try await LocalPipeline(db: db).resolvePlaces(in: scopePath, hiding: [hiddenPath])
        }
        let verifyDB = try Database(url: dbURL)
        check(try verifyDB.record(path: visibleFile.path)?.place?.locality == "San Francisco")
        check(try verifyDB.record(path: hiddenFile.path)?.place == nil)

        // AIPipeline.run rejects immediately when localOnly = true on disk.
        try localOnlyCfg.save()
        var threwAIBlocked = false
        do {
            try runAsync {
                let db = try Database(url: dbURL)
                _ = try await AIPipeline(db: db, config: AppConfig()).run(AIPipeline.Options())
            }
        } catch is AppConfig.NetworkDisabled { threwAIBlocked = true }
        check(threwAIBlocked)
    }
}

// MARK: 3. LibraryRecovery & Error Classification

func libraryRecoveryAndErrorChecks() throws {
    try withScratchFolder { root in
        let fm = FileManager.default
        let sourceURL = root.appendingPathComponent("source.sqlite")
        let photo = root.appendingPathComponent("family.jpg")
        let snapshot: URL
        do {
            let db = try Database(url: sourceURL)
            var r = MediaRecord(file: photo, kind: .photo, digest: "fam1", size: 42)
            r.userVerdict = .keep
            try db.upsert(r, featurePrint: nil)
            snapshot = try db.backup(reason: "snap")
        }

        // 3a. Restore onto a corrupt DB (with stale -wal and -shm) preserves raw byte-verified backup and restores cleanly.
        let corruptTarget = root.appendingPathComponent("corrupt/keepwise.sqlite")
        try fm.createDirectory(at: corruptTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbage = Data("CORRUPT-SQLITE-BYTES".utf8)
        let staleWal = Data("STALE-WAL-BYTES".utf8)
        let staleShm = Data("STALE-SHM-BYTES".utf8)
        try garbage.write(to: corruptTarget)
        try staleWal.write(to: URL(fileURLWithPath: corruptTarget.path + "-wal"))
        try staleShm.write(to: URL(fileURLWithPath: corruptTarget.path + "-shm"))

        let corruptBackup = try LibraryRecovery.restore(snapshot, to: corruptTarget)
        check(try Data(contentsOf: corruptBackup) == garbage)
        check(try Data(contentsOf: URL(fileURLWithPath: corruptBackup.path + "-wal")) == staleWal)
        check(try Data(contentsOf: URL(fileURLWithPath: corruptBackup.path + "-shm")) == staleShm)
        check(!fm.fileExists(atPath: corruptTarget.path + "-wal"))
        check(!fm.fileExists(atPath: corruptTarget.path + "-shm"))
        check(try Database(url: corruptTarget).record(path: photo.path)?.userVerdict == .keep)
        // Routine backups prune `backups/` to 12; the copy of a replaced library lives outside it.
        check(corruptBackup.deletingLastPathComponent().lastPathComponent == "before-restore")
        do {
            let db = try Database(url: corruptTarget)
            for _ in 0..<14 { try db.backup(reason: "before-scan") }
        }
        check(fm.fileExists(atPath: corruptBackup.path))

        // 3b. Restore onto a missing DB (even when parent directories do not exist yet).
        let missingTarget = root.appendingPathComponent("missing-parent/deep/keepwise.sqlite")
        _ = try LibraryRecovery.restore(snapshot, to: missingTarget)
        check(try Database(url: missingTarget).record(path: photo.path)?.userVerdict == .keep)

        // 3c. Abort restore if precautionary backup directory cannot be created/written.
        let blockedDir = root.appendingPathComponent("blocked-backup")
        try fm.createDirectory(at: blockedDir, withIntermediateDirectories: true)
        let blockedTarget = blockedDir.appendingPathComponent("keepwise.sqlite")
        try garbage.write(to: blockedTarget)
        try Data("not-a-dir".utf8).write(to: blockedDir.appendingPathComponent("backups"))
        check((try? LibraryRecovery.restore(snapshot, to: blockedTarget)) == nil)
        check(try Data(contentsOf: blockedTarget) == garbage)

        // 3d. Pre-upgrade read-only DB without `.access`: opening it creates zero files and reads work.
        let preUpgradeDir = root.appendingPathComponent("pre-upgrade")
        try fm.createDirectory(at: preUpgradeDir, withIntermediateDirectories: true)
        let preUpgradeDB = preUpgradeDir.appendingPathComponent("keepwise.sqlite")
        try fm.copyItem(at: snapshot, to: preUpgradeDB)
        let filesBefore = Set(try fm.contentsOfDirectory(atPath: preUpgradeDir.path))
        check(!filesBefore.contains("keepwise.sqlite.access"))
        do {
            let ro = try Database(readOnly: preUpgradeDB)
            let filesWhileOpen = Set(try fm.contentsOfDirectory(atPath: preUpgradeDir.path))
            check(filesWhileOpen == filesBefore)
            check(try ro.record(path: photo.path)?.userVerdict == .keep)
        }
        // A writable open creates `.access`; afterwards a read-only reader blocks restore.
        _ = try Database(url: preUpgradeDB)
        do {
            let ro = try Database(readOnly: preUpgradeDB)
            var threwLocked = false
            do { _ = try LibraryRecovery.restore(snapshot, to: preUpgradeDB) } catch DBError.locked { threwLocked = true }
            check(threwLocked)
            withExtendedLifetime(ro) {}
        }
        // Once the reader closes, restore succeeds.
        _ = try LibraryRecovery.restore(snapshot, to: preUpgradeDB)

        // 3e. WAL-mode backup validation inside a read-only directory (no -shm write access).
        let walDir = root.appendingPathComponent("wal-ro")
        try fm.createDirectory(at: walDir, withIntermediateDirectories: true)
        let walFile = walDir.appendingPathComponent("wal.sqlite")
        do {
            let db = try Database(url: walFile, cache: false)
            try db.upsert(MediaRecord(file: photo, kind: .photo, digest: "w1", size: 5), featurePrint: nil)
        }
        try? fm.removeItem(atPath: walFile.path + ".access")
        try? fm.removeItem(atPath: walFile.path + "-wal")
        try? fm.removeItem(atPath: walFile.path + "-shm")
        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: walDir.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: walDir.path) }
            try LibraryRecovery.validate(walFile)
        }

        // 3f. Distinct locked vs unavailable vs corrupt error classification.
        let corruptOnly = root.appendingPathComponent("notadb.sqlite")
        try Data("definitely not sqlite".utf8).write(to: corruptOnly)
        var gotCorruptRO = false
        do { _ = try Database(readOnly: corruptOnly) } catch DBError.corrupt { gotCorruptRO = true }
        check(gotCorruptRO)
        var gotCorruptValidate = false
        do { try LibraryRecovery.validate(corruptOnly) } catch DBError.corrupt { gotCorruptValidate = true }
        check(gotCorruptValidate)

        let nonexistent = root.appendingPathComponent("does-not-exist.sqlite")
        var gotUnavailableRO = false
        do { _ = try Database(readOnly: nonexistent) } catch DBError.unavailable { gotUnavailableRO = true }
        check(gotUnavailableRO)
        var gotUnavailableValidate = false
        do { try LibraryRecovery.validate(nonexistent) } catch DBError.unavailable { gotUnavailableValidate = true }
        check(gotUnavailableValidate)

        if case .locked(let m) = DBError.classify(code: SQLITE_BUSY, message: "database is locked") {
            check(m.lowercased().contains("locked") || m.lowercased().contains("busy"))
        } else { check(false) }
        if case .unavailable(let m) = DBError.classify(code: SQLITE_CANTOPEN, message: "unable to open") {
            check(m.lowercased().contains("unavailable"))
        } else { check(false) }
        if case .corrupt(let m) = DBError.classify(code: SQLITE_CORRUPT, message: "malformed") {
            check(m.lowercased().contains("corrupt") || m.lowercased().contains("damaged"))
        } else { check(false) }
    }
}

// MARK: 4. Database.markFolderReviewed(_:hiding:)

func folderReviewHidingChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("folders.sqlite"))
        for rel in ["Trip/a.jpg", "Trip/Keep/b.jpg", "Trip/HiddenSub/c.jpg", "Trip/HiddenSub/Deep/d.jpg"] {
            let f = root.appendingPathComponent(rel)
            try db.upsert(MediaRecord(file: f, kind: .photo, digest: rel, size: 10), featurePrint: nil)
        }
        let trip = root.appendingPathComponent("Trip").path
        let keep = root.appendingPathComponent("Trip/Keep").path
        let hidden = root.appendingPathComponent("Trip/HiddenSub").path
        let deep = root.appendingPathComponent("Trip/HiddenSub/Deep").path

        let count = try db.markFolderReviewed(trip, hiding: [hidden])
        check(count == 2)
        let reviews = try db.folderReviews()
        check(reviews[trip] != nil)
        check(reviews[keep] != nil)
        check(reviews[hidden] == nil)
        check(reviews[deep] == nil)

        try db.unmarkFolderReviewed(keep)
        let afterUnmark = try db.folderReviews()
        check(afterUnmark[keep] == nil && afterUnmark[trip] == nil)
    }
}

// MARK: 5. MoveLog.noteTrashed, torn-line safety, lazy log, burnt token & (from, to) dedup

func moveLogAndApprovalSafetyChecks() throws {
    try withScratchFolder { root in
        let fm = FileManager.default
        let db = try Database(url: root.appendingPathComponent("moves.sqlite"))
        let backupsDir = root.appendingPathComponent("backups")

        // 5a. Lazy move log: stale preview creates NO destination dir, NO backup, NO log.
        let f1 = root.appendingPathComponent("stale.jpg")
        try Data("v1".utf8).write(to: f1)
        try db.upsert(MediaRecord(file: f1, kind: .photo, digest: try Hashing.sha256(of: f1), size: 2), featurePrint: nil)
        let preview = try LibraryActions.partition([f1.path], db: db, destination: nil, captureFingerprints: true)
        try Data("v2".utf8).write(to: f1) // mutate after preview
        let lazyDest = root.appendingPathComponent("lazy-aside")
        let staleRes = try LibraryActions.moveFiles(paths: [f1.path], to: lazyDest, db: db, approvedFingerprints: preview.fingerprints)
        check(staleRes.moves.isEmpty && staleRes.skipped.count == 1 && staleRes.log == nil)
        check(!fm.fileExists(atPath: lazyDest.path))
        check(!fm.fileExists(atPath: backupsDir.path))

        // 5b. MoveLog.noteTrashed + manifest.trashed + torn-line append safety.
        let a = root.appendingPathComponent("a.jpg"), b = root.appendingPathComponent("b.jpg")
        try Data("aaa".utf8).write(to: a)
        try Data("bbb".utf8).write(to: b)
        try db.upsert(MediaRecord(file: a, kind: .photo, digest: try Hashing.sha256(of: a), size: 3), featurePrint: nil)
        try db.upsert(MediaRecord(file: b, kind: .photo, digest: try Hashing.sha256(of: b), size: 3), featurePrint: nil)
        let aside = root.appendingPathComponent("aside")
        let moved = try LibraryActions.moveFiles(paths: [a.path, b.path], to: aside, db: db)
        check(moved.moves.count == 2)
        let logURL = moved.log!
        let m0 = try LibraryActions.manifest(log: logURL, db: db)
        check(m0.trashable.count == 2 && m0.trashed == 0)

        try LibraryActions.MoveLog.noteTrashed([m0.trashable[0]], in: logURL)
        let m1 = try LibraryActions.manifest(log: logURL, db: db)
        check(m1.trashed == 1 && m1.ready.count == 1)

        // Append a torn JSON line without trailing newline, then call noteTrashed again.
        let fh = try FileHandle(forUpdating: logURL)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data("{\"from\":\"/torn-mid-write".utf8))
        try fh.close()
        try LibraryActions.MoveLog.noteTrashed([m1.ready[0]], in: logURL)
        let m2 = try LibraryActions.manifest(log: logURL, db: db)
        check(m2.trashed == 2 && m2.ready.isEmpty)

        // 5c. manifest deduplicates by (from, to) so a failed move isn't dropped when another source used the same `to`.
        let sharedDst = aside.appendingPathComponent("same.jpg")
        try Data("ok".utf8).write(to: sharedDst)
        let okDigest = Hashing.fullSHA256(sharedDst)!
        var failEntry = LibraryActions.Move(from: root.appendingPathComponent("x.jpg").path, to: sharedDst.path)
        failEntry.failed = "permission denied"
        var okEntry = LibraryActions.Move(from: root.appendingPathComponent("y.jpg").path, to: sharedDst.path)
        okEntry.digest = okDigest
        okEntry.committed = true
        let dedupLog = aside.appendingPathComponent("dedup.jsonl")
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let lines = try [failEntry, okEntry].map { try enc.encode($0) + Data([0x0A]) }.reduce(Data(), +)
        try lines.write(to: dedupLog)
        let dedupManifest = try LibraryActions.manifest(log: dedupLog, db: db)
        check(dedupManifest.issues.count == 1 && dedupManifest.ready.count == 1)

        // 5d. copyAcrossVolumes rejects digest mismatch (concurrent edit race) and leaves original untouched.
        let srcVol = root.appendingPathComponent("vol-src.dat")
        let dstVol = root.appendingPathComponent("vol-dst.dat")
        try Data("hello".utf8).write(to: srcVol)
        var threwDigestMismatch = false
        do {
            try LibraryActions.copyAcrossVolumes(srcVol, to: dstVol, expectedSize: 5, expectedDigest: "deadbeef") { _ in
                fatalError("should not remove source")
            }
        } catch { threwDigestMismatch = true }
        check(threwDigestMismatch && fm.fileExists(atPath: srcVol.path) && !fm.fileExists(atPath: dstVol.path))

        // 5e. Cloud placeholder & symlink skipped by partition; MoveApprovalStore canonicalizes fingerprints & burns on mismatch.
        let cloudFile = root.appendingPathComponent("cloud.jpg")
        try Data("c".utf8).write(to: cloudFile)
        try db.upsert(MediaRecord(file: cloudFile, kind: .photo, digest: "cloud:abc", size: 1), featurePrint: nil)
        let symTarget = root.appendingPathComponent("real.jpg")
        try Data("r".utf8).write(to: symTarget)
        let symFile = root.appendingPathComponent("sym.jpg")
        try fm.createSymbolicLink(at: symFile, withDestinationURL: symTarget)
        try db.upsert(MediaRecord(file: symFile, kind: .photo, digest: try Hashing.sha256(of: symTarget), size: 1), featurePrint: nil)
        let splitBad = try LibraryActions.partition([cloudFile.path, symFile.path], db: db, destination: aside)
        check(splitBad.movable.isEmpty && splitBad.skipped.count == 2)

        let store = LibraryActions.MoveApprovalStore(ttl: 60)
        let tok = store.issue(paths: [symTarget.path], destination: aside, includeProtected: false,
                              fingerprints: [symTarget.path: "fp1"])
        check(store.consumePreview(token: tok, destination: root.appendingPathComponent("other"), includeProtected: false) == nil)
        check(store.consumePreview(token: tok, destination: aside, includeProtected: false) == nil) // burned!
        let tok2 = store.issue(paths: [symTarget.path], destination: aside, includeProtected: false,
                               fingerprints: [symTarget.path: "fp1"])
        let okPreview = store.consumePreview(token: tok2, destination: aside, includeProtected: false)
        check(okPreview?.fingerprints[Keepwise.canonicalPath(symTarget.path)] == "fp1")
    }
}

// MARK: 6. Companion Edge Cases & Folder Unit (.DS_Store / symlink)

func companionAndUnitEdgeCaseChecks() throws {
    try withScratchFolder { root in
        let fm = FileManager.default
        let db = try Database(url: root.appendingPathComponent("companions.sqlite"))
        let aside = root.appendingPathComponent("aside")

        func addFile(_ name: String, kind: MediaKind = .photo, data: Data = Data([1, 2, 3])) throws -> URL {
            let u = root.appendingPathComponent(name)
            try data.write(to: u)
            try db.upsert(MediaRecord(file: u, kind: kind, digest: try Hashing.sha256(of: u), size: Int64(data.count)), featurePrint: nil)
            return u
        }

        // ProRAW Live Photo: IMG_1.DNG + IMG_1.MOV
        let dng = try addFile("IMG_1.DNG")
        let mov = try addFile("IMG_1.MOV", kind: .video)
        // Editable raster/design formats with .xmp/.aae
        let png = try addFile("photo.png")
        try Data("<xmp/>".utf8).write(to: root.appendingPathComponent("photo.xmp"))
        let webp = try addFile("art.webp")
        try Data("<xmp/>".utf8).write(to: root.appendingPathComponent("art.xmp"))
        let avif = try addFile("pic.avif")
        try Data("<aae/>".utf8).write(to: root.appendingPathComponent("pic.aae"))
        let psd = try addFile("design.psd")
        try Data("<xmp/>".utf8).write(to: root.appendingPathComponent("design.xmp"))
        // iOS edited companion pairs
        let iosEdited = try addFile("IMG_E1234.JPG")
        try Data("<aae/>".utf8).write(to: root.appendingPathComponent("IMG_1234.AAE"))
        let iosEditedO = try addFile("IMG_E5678.JPG")
        try Data("<aae/>".utf8).write(to: root.appendingPathComponent("IMG_O5678.AAE"))
        // NFC vs NFD accented companion names
        let nfcStill = try addFile("caf\u{00E9}.heic")
        _ = try addFile("cafe\u{0301}.mov", kind: .video)

        let blockedPaths = [dng, mov, png, webp, avif, psd, iosEdited, iosEditedO, nfcStill].map(\.path)
        let split = try LibraryActions.partition(blockedPaths, db: db, destination: aside)
        check(split.movable.isEmpty && split.protected.isEmpty && split.skipped.count == blockedPaths.count)

        // IMG_1-edited.jpg must NOT steal IMG_1.jpg's Takeout sidecar when moving.
        let takeoutDir = root.appendingPathComponent("takeout")
        try fm.createDirectory(at: takeoutDir, withIntermediateDirectories: true)
        let orig = takeoutDir.appendingPathComponent("IMG_42.jpg")
        let edited = takeoutDir.appendingPathComponent("IMG_42-edited.jpg")
        let origSide = takeoutDir.appendingPathComponent("IMG_42.jpg.supplemental-metadata.json")
        try Data("orig".utf8).write(to: orig)
        try Data("edit".utf8).write(to: edited)
        try Data("{\"title\":\"IMG_42.jpg\",\"photoTakenTime\":{\"timestamp\":\"1700000000\"}}".utf8).write(to: origSide)
        try db.upsert(MediaRecord(file: edited, kind: .photo, digest: try Hashing.sha256(of: edited), size: 4), featurePrint: nil)
        DirectoryListingCache.shared.invalidate(takeoutDir)
        check(TakeoutSidecar.find(for: edited)?.lastPathComponent == origSide.lastPathComponent)
        check(TakeoutSidecar.findOwned(for: edited) == nil)
        let editedMoved = try LibraryActions.moveFiles(paths: [edited.path], to: aside, db: db)
        check(editedMoved.moves.count == 1)
        check(editedMoved.moves[0].sidecarFrom == nil)
        check(fm.fileExists(atPath: origSide.path))

        // Folder unit containing .DS_Store, AppleDouble ._*, and an internal symlink moves and undoes cleanly.
        let pkg = root.appendingPathComponent("Deck.pages")
        try fm.createDirectory(at: pkg, withIntermediateDirectories: true)
        let contentFile = pkg.appendingPathComponent("index.xml")
        try Data("<doc/>".utf8).write(to: contentFile)
        try Data("ds".utf8).write(to: pkg.appendingPathComponent(".DS_Store"))
        try Data("ad".utf8).write(to: pkg.appendingPathComponent("._index.xml"))
        try fm.createSymbolicLink(atPath: pkg.appendingPathComponent("alias.xml").path, withDestinationPath: "index.xml")
        var unitRec = MediaRecord(file: pkg, kind: .document, digest: "unit:deck", size: 6)
        unitRec.unit = "package"
        try db.upsert(unitRec, featurePrint: nil)
        let unitPart = try LibraryActions.partition([pkg.path], db: db, destination: aside, captureFingerprints: true)
        check(unitPart.movable == [pkg.path] && unitPart.fingerprints.count == 1)
        let unitMoved = try LibraryActions.moveFiles(paths: [pkg.path], to: aside, db: db, approvedFingerprints: unitPart.fingerprints)
        check(unitMoved.moves.count == 1)
        // Finder adding/removing .DS_Store inside the moved folder must not invalidate the manifest.
        try? fm.removeItem(at: URL(fileURLWithPath: unitMoved.moves[0].to).appendingPathComponent(".DS_Store"))
        let unitManifest = try LibraryActions.manifest(log: unitMoved.log!, db: db)
        check(unitManifest.ready.count == 1 && unitManifest.issues.isEmpty)
        check(try LibraryActions.undoMoves(log: unitMoved.log!, db: db).restored == 1)
    }
}

// MARK: 7. Future-Dated Documents/Tickets, AI Prompt Privacy & Learning Wording

func futureDocumentAndPrivacyPromptChecks() throws {
    let now = DateSanity.make(2026, 6, 1)!
    let farFuture = DateSanity.make(2029, 3, 15)!

    // DateSanity: plausible rejects future photo capture dates, plausibleDocumentDate allows up to 15 years.
    check(DateSanity.plausible(farFuture, now: now) == nil)
    check(DateSanity.plausibleDocumentDate(farFuture, now: now) == farFuture)
    check(DateSanity.plausibleDocumentDate(DateSanity.make(2050, 1, 1)!, now: now) == nil)

    // Recognizer.retention handles future dates > 400 days and labels like check-in, maturity, valid through.
    let futureTicket = Recognizer.recognize(
        text: "Booking Confirmation\nHotel Grand\nCheck-in: 15-03-2029\nPNR: AB1234",
        filename: "hotel_booking.pdf",
        fallbackDate: now,
        now: now
    )
    check(futureTicket?.docClass == "ticket")
    check(futureTicket?.keyDate == farFuture)
    check((futureTicket?.expires ?? .distantPast) > farFuture)

    let futureFD = Recognizer.recognize(
        text: "Fixed Deposit Receipt\nDeposit No: 9988\nMaturity Date: 20-08-2034",
        filename: "fd.pdf",
        fallbackDate: now,
        now: now
    )
    check(futureFD?.docClass == "fixed_deposit")
    check(futureFD?.keyDate == DateSanity.make(2034, 8, 20)!)

    let futureOffer = Recognizer.recognize(
        text: "Coupon code SAVE50\nValid through: 31-12-2028",
        filename: "coupon.png",
        fallbackDate: now,
        now: now
    )
    check(futureOffer?.docClass == "offer")
    check(futureOffer?.expires == DateSanity.make(2028, 12, 31)!)

    // Rules.paperwork & Rules.verdict never mark an unexpired future ticket or future-dated document as junk.
    var ticketRec = MediaRecord(file: URL(fileURLWithPath: "/docs/Flight_2029-03-15.pdf"), kind: .document, digest: "t1", size: 100)
    ticketRec.docClass = futureTicket?.docClass
    ticketRec.expires = futureTicket?.expires
    ticketRec.bestDate = farFuture
    check(Rules.onDevice(ticketRec, now: now)?.0 == .document)
    check(Rules.verdict(ticketRec, config: AppConfig()).0 == .document)

    var expiredTicket = MediaRecord(file: URL(fileURLWithPath: "/docs/OldFlight.pdf"), kind: .document, digest: "t2", size: 100)
    expiredTicket.docClass = "ticket"
    expiredTicket.expires = DateSanity.make(2022, 1, 1)!
    // Shown as the day of the trip, not the later day the file stops being worth keeping.
    check(expiredTicket.ticketDay == DateSanity.make(2021, 7, 1)!)
    check(ticketRec.ticketDay == farFuture)
    check(Rules.onDevice(expiredTicket, now: now)?.0 == .junk)

    // Future-dated generic document without docClass is still protected from auto-junk.
    var futureDoc = MediaRecord(file: URL(fileURLWithPath: "/docs/Conference_2029-03-15.pdf"), kind: .document, digest: "d1", size: 100)
    futureDoc.bestDate = Date().addingTimeInterval(365 * 86400)
    var lowAI = AIResult(); var lowDec = DecisionSummary(); lowDec.keep = 0.05; lowDec.outdated = 0.9; lowAI.decision = lowDec
    futureDoc.ai = lowAI
    check(Rules.verdict(futureDoc, config: AppConfig()).0 != .junk)

    // Prompts.fileContext includes Today's date (YYYY-MM-DD).
    let fileCtx = Prompts.fileContext(for: ticketRec, now: now)
    check(fileCtx.contains("Today: 2026-06-01"))

    // Prompts.context omits street/house address and only sends city/region/country.
    var photoRec = MediaRecord(file: URL(fileURLWithPath: "/photos/home.jpg"), kind: .photo, digest: "p1", size: 100)
    photoRec.place = PlaceInfo(name: "42 Oak Street", locality: "Austin", subLocality: "Hyde Park",
                               adminArea: "Texas", country: "United States",
                               formatted: "42 Oak Street, Hyde Park, Austin, Texas, United States")
    photoRec.takeout = TakeoutInfo(people: ["Priya Sharma", "Rohan Verma"])
    let photoCtx = Prompts.context(for: photoRec)
    check(photoCtx.contains("Austin, Texas, United States"))
    check(!photoCtx.contains("42 Oak Street") && !photoCtx.contains("Hyde Park"))

    // Prompts.describePrompt omits raw personal names and includes ID/card/account masking instruction.
    let descPrompt = Prompts.describePrompt(for: photoRec)
    check(!descPrompt.contains("Priya Sharma") && !descPrompt.contains("Rohan Verma"))
    check(descPrompt.contains("Tagged people count: 2"))
    check(descPrompt.contains("Mask account, card and ID numbers as XXXX1234"))
    check(!Prompts.cloudDisclosure.isEmpty)

    // Learning suggestion wording uses "marked ... for cleanup — mark the other ... for cleanup".
    let sug = Learning.Suggestion(key: "source:whatsapp", verdict: .junk, labelled: 10, agreeing: 10, count: 25, bytes: 1_000_000)
    check(sug.description.contains("You marked 10 of 10"))
    check(sug.description.contains("for cleanup — mark the other 25 for cleanup"))
    check(!sug.description.lowercased().contains("junk"))
}

// MARK: 8. Unreadable Subfolder / Unit / File During Scan & Offline Drive Duplicate Preservation

func unreadableScanPreservationChecks() throws {
    try withScratchFolder { scratch in
        let fm = FileManager.default
        let root = URL(fileURLWithPath: Keepwise.canonicalPath(scratch.path), isDirectory: true)
        let dbURL = root.appendingPathComponent("scan.sqlite")
        let lib = root.appendingPathComponent("Lib", isDirectory: true)
        let sub = lib.appendingPathComponent("Sub", isDirectory: true)
        let proj = lib.appendingPathComponent("MyApp", isDirectory: true)
        let pkg = lib.appendingPathComponent("Notes.pages", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(at: proj.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: pkg, withIntermediateDirectories: true)

        let note = lib.appendingPathComponent("note.txt")
        let inside = sub.appendingPathComponent("inside.txt")
        let projFile = proj.appendingPathComponent("main.swift")
        let pkgFile = pkg.appendingPathComponent("index.xml")
        try Data("hello world".utf8).write(to: note)
        try Data("nested file".utf8).write(to: inside)
        try Data("print(1)".utf8).write(to: projFile)
        try Data("<pages/>".utf8).write(to: pkgFile)

        // Initial healthy scan.
        let libPath = lib.path
        try runAsync {
            let db = try Database(url: dbURL)
            _ = try await LocalPipeline(db: db).scan(URL(fileURLWithPath: libPath))
        }

        // Attach rich metadata to note.txt and verify units were indexed with >0 files/bytes.
        let noteSha: String
        let projBytes: Int64
        let pkgBytes: Int64
        do {
            let db = try Database(url: dbURL)
            guard var nr = try db.record(path: note.path),
                  let pr = try db.record(path: proj.path),
                  let pkr = try db.record(path: pkg.path) else {
                fatalError("Expected initial scan records")
            }
            check((pr.unitFiles ?? 0) > 0 && pr.sizeBytes > 0)
            check((pkr.unitFiles ?? 0) > 0 && pkr.sizeBytes > 0)
            noteSha = nr.sha256
            projBytes = pr.sizeBytes
            pkgBytes = pkr.sizeBytes

            nr.gps = GPSInfo(latitude: 12.97, longitude: 77.59, altitude: nil, source: "exif")
            nr.place = PlaceInfo(locality: "Bengaluru", adminArea: "Karnataka", country: "India", formatted: "Bengaluru, Karnataka, India")
            nr.docClass = "utility_bill"
            nr.exactDuplicateOf = "/other/orig.txt"
            var ai = AIResult(); var d = DecisionSummary(); d.keep = 0.9; ai.decision = d
            nr.ai = ai
            try db.upsert(nr, featurePrint: nil)

            // Also seed an offline volume duplicate pair to verify DuplicateFinder doesn't clear exact_dup_of.
            let offlineOrig = "/Volumes/Keepwise-Offline-Test-\(UUID().uuidString)/orig.jpg"
            let offlineDup = (offlineOrig as NSString).deletingLastPathComponent + "/copy.jpg"
            let r1 = MediaRecord(file: URL(fileURLWithPath: offlineOrig), kind: .photo, digest: String(repeating: "a", count: 64), size: 500)
            var r2 = MediaRecord(file: URL(fileURLWithPath: offlineDup), kind: .photo, digest: String(repeating: "a", count: 64), size: 500)
            r2.exactDuplicateOf = offlineOrig
            try db.upsert(r1, featurePrint: nil)
            try db.upsert(r2, featurePrint: nil)
            _ = try DuplicateFinder.run(db: db)
            check(try db.record(path: offlineDup)?.exactDuplicateOf == offlineOrig)
        }

        guard geteuid() != 0 else { return }

        // Make file, subfolder, project unit, and package unit unreadable, then rescan.
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: note.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sub.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: proj.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: pkg.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: note.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: proj.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pkg.path)
        }

        try runAsync {
            let db = try Database(url: dbURL)
            var opts = LocalPipeline.Options()
            opts.rescanUnchanged = true
            _ = try await LocalPipeline(db: db, options: opts).scan(URL(fileURLWithPath: libPath))
        }

        let db = try Database(url: dbURL)
        let afterNote = try db.record(path: note.path)!
        check(afterNote.sha256 == noteSha)
        check(afterNote.ai?.decision?.keep == 0.9)
        check(afterNote.place?.locality == "Bengaluru")
        check(afterNote.gps != nil)
        check(afterNote.docClass == "utility_bill")
        check(afterNote.missing != true)
        check(afterNote.errors.contains { $0.hasPrefix("unreadable:") })

        let afterInside = try db.record(path: inside.path)!
        check(afterInside.missing != true)

        let afterProj = try db.record(path: proj.path)!
        check(afterProj.missing != true)
        check((afterProj.unitFiles ?? 0) > 0 && afterProj.sizeBytes == projBytes)

        let afterPkg = try db.record(path: pkg.path)!
        check(afterPkg.missing != true)
        check((afterPkg.unitFiles ?? 0) > 0 && afterPkg.sizeBytes == pkgBytes)
    }
}

// MARK: 9. ReviewDecisions.canFlagForCleanup & Folder Units

func reviewDecisionsUnitChecks() throws {
    let winner = MediaRecord(file: URL(fileURLWithPath: "/r/win.jpg"), kind: .photo, digest: "w", size: 10)
    let normal = MediaRecord(file: URL(fileURLWithPath: "/r/other.jpg"), kind: .photo, digest: "o", size: 10)
    var folderUnit = MediaRecord(file: URL(fileURLWithPath: "/r/MyProject"), kind: .other, digest: "unit:p", size: 100)
    folderUnit.unit = "project"
    var pkgUnit = MediaRecord(file: URL(fileURLWithPath: "/r/Doc.pages"), kind: .document, digest: "unit:d", size: 100)
    pkgUnit.unit = "package"

    check(normal.canFlagForCleanup)
    check(!folderUnit.canFlagForCleanup)
    check(!pkgUnit.canFlagForCleanup)

    let changes = ComparisonDecisions.changes(keeping: winner.path, in: [winner, normal, folderUnit, pkgUnit])
    check(changes == [winner.path: .keep, normal.path: .junk])

    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("review.sqlite"))
        var u = MediaRecord(file: root.appendingPathComponent("AppProj"), kind: .other, digest: "unit:app", size: 50)
        u.unit = "project"
        try db.upsert(u, featurePrint: nil)
        check(try !db.saveReviewedChoice(path: u.path, digest: u.sha256, expected: nil, choice: .junk, together: false))
        check(try db.record(path: u.path)?.userVerdict == nil)
    }
}
