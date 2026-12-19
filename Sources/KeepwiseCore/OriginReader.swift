import Foundation
import CoreServices

/// Where a file came from and how it has been used: Spotlight usage/download attributes, the quarantine xattr
/// written by browsers and messaging apps, Finder tags and the creation date. Cheap, never reads file content,
/// and every source is optional (Spotlight answers nothing on SMB/NTFS volumes, which is fine).
public enum OriginReader {
    public static func read(_ url: URL, created: Date?, trustCreated: Bool, useSpotlight: Bool) -> FileOrigin? {
        var o = FileOrigin()
        if trustCreated { o.created = DateSanity.plausible(created) }
        if useSpotlight, let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            func attr(_ k: CFString) -> AnyObject? { MDItemCopyAttribute(item, k) as AnyObject? }
            o.lastUsed = DateSanity.plausible(attr(kMDItemLastUsedDate) as? Date)
            let used = (attr("kMDItemUsedDates" as CFString) as? [Date])?.count
            o.useCount = (attr("kMDItemUseCount" as CFString) as? NSNumber)?.intValue ?? used
            if let w = attr(kMDItemWhereFroms) as? [String], !w.isEmpty { o.whereFrom = w.filter { !$0.isEmpty } }
            if let d = attr("kMDItemDownloadedDate" as CFString) as? [Date] { o.downloaded = DateSanity.plausible(d.first) }
            else if let d = attr("kMDItemDownloadedDate" as CFString) as? Date { o.downloaded = DateSanity.plausible(d) }
            if let t = attr("kMDItemUserTags" as CFString) as? [String], !t.isEmpty { o.finderTags = t }
        }
        if o.finderTags == nil, let tags = try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames, !tags.isEmpty { o.finderTags = tags }
        if let q = quarantine(url) {
            o.quarantineAgent = q.agent
            if o.downloaded == nil { o.downloaded = DateSanity.plausible(q.date) }
        }
        let empty = o.created == nil && o.lastUsed == nil && o.useCount == nil && o.downloaded == nil && o.whereFrom == nil
            && o.quarantineAgent == nil && o.finderTags == nil
        return empty ? nil : o
    }

    /// com.apple.quarantine = "flags;hex-seconds;agent;uuid".
    public static func quarantine(_ url: URL) -> (agent: String?, date: Date?)? {
        let name = "com.apple.quarantine"
        let n = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard n > 0, n < 4096 else { return nil }
        var buf = [UInt8](repeating: 0, count: n)
        guard getxattr(url.path, name, &buf, n, 0, XATTR_NOFOLLOW) == n else { return nil }
        return parseQuarantine(String(decoding: buf, as: UTF8.self))
    }

    public static func parseQuarantine(_ s: String) -> (agent: String?, date: Date?)? {
        let parts = s.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return nil }
        let date = UInt64(parts[1], radix: 16).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let agent = parts[2].trimmingCharacters(in: .whitespaces)
        return (agent.isEmpty ? nil : agent, date)
    }

    /// Restore guard: when most files in one folder were created within the same minute (a backup restore or a
    /// bulk copy), creation dates say when they were copied, not made. Returns the folders not to trust.
    public static func untrustedCreationFolders(_ created: [String: [Date]]) -> Set<String> {
        var out = Set<String>()
        for (folder, dates) in created where dates.count >= 5 {
            let s = dates.sorted()
            var best = 0, j = 0
            for i in s.indices {
                while s[i].timeIntervalSince(s[j]) > 60 { j += 1 }
                best = max(best, i - j + 1)
            }
            if best >= 5 && Double(best) >= Double(s.count) * 0.6 { out.insert(folder) }
        }
        return out
    }
}

/// Online-only cloud files (iCloud Drive "optimised storage", Google Drive / OneDrive / Dropbox File Provider
/// placeholders). Reading, hashing or previewing them would download them, so they are judged by name only.
public enum CloudPlaceholder {
    /// SF_DATALESS from <sys/stat.h>: the file's data lives in the cloud.
    public static let datalessFlag: UInt32 = 0x40000000

    public static func isDataless(flags: UInt32) -> Bool { flags & datalessFlag != 0 }

    public static func isDataless(_ url: URL) -> Bool {
        var st = stat()
        if lstat(url.path, &st) == 0, isDataless(flags: st.st_flags) { return true }
        if let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           v.isUbiquitousItem == true, let s = v.ubiquitousItemDownloadingStatus, s == .notDownloaded {
            return true
        }
        return false
    }
}
