import SwiftUI
import KeepwiseCore

struct SafeShareButton: View {
    let paths: [String]
    @Environment(LibraryStore.self) private var store
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { Label(paths.count == 1 ? "Share…" : "Share Selected…", systemImage: "square.and.arrow.up") }
            .scaledButton()
            .sheet(isPresented: $showing) { SharePreview(paths: paths).environment(store).textSizeRoot() }
    }
}

struct SharePreview: View {
    let paths: [String]
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var originals = false
    @State private var preparing = true
    @State private var readyItems: [ReadyItem] = []
    @State private var excluded = ExclusionSummary()
    @State private var error: String?
    @State private var directory = FileManager.default.temporaryDirectory.appendingPathComponent("Keepwise-Share-\(UUID().uuidString)")

    private static let previewLimit = 12

    private struct ReadyItem: Identifiable, Sendable {
        let id: String
        let path: String
        let filename: String
        let sha: String
        let kind: MediaKind
        let url: URL
    }

    private struct ExclusionSummary: Sendable {
        var privateCount = 0
        var folderCount = 0
        var videoCount = 0
        var otherCount = 0
        var offlineOrMissingCount = 0
        var failedCount = 0

        var breakdown: String {
            var parts: [String] = []
            if privateCount > 0 { parts.append("\(privateCount.formatted()) private") }
            if folderCount > 0 { parts.append("\(folderCount.formatted()) \(folderCount == 1 ? "whole folder" : "whole folders")") }
            if offlineOrMissingCount > 0 { parts.append("\(offlineOrMissingCount.formatted()) on a drive that isn’t connected, or missing") }
            if failedCount > 0 { parts.append("\(failedCount.formatted()) couldn’t convert") }
            return parts.joined(separator: " · ")
        }
    }

    private var needsOriginal: Int { excluded.videoCount + excluded.otherCount }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(paths.count == 1 ? "Share this file" : "Share \(paths.count.fileCountText)").font(Theme.caption(21, weight: .bold))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("What to share", selection: $originals) {
                        Text("Photos without location").tag(false)
                        Text("Original files").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    Text(originals
                         ? "The files exactly as they are. Photos can include where and when they were taken."
                         : "Makes a copy of each photo without its location, camera or date. What the picture itself shows stays, so check it first.")
                        .font(.system(size: Theme.sz(12.5)))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if preparing {
                        ProgressView("Preparing files…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(readyItems.isEmpty ? "Nothing to share this way" : "\(readyItems.count.fileCountText) ready to share")
                                .font(.system(size: Theme.sz(14), weight: .semibold))
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                            if needsOriginal > 0 {
                                Text(readyItems.isEmpty ? "Videos and documents can only be shared as the original file."
                                                        : "\(needsOriginal.fileCountText) left out: videos and documents can only be shared as the original file.")
                                    .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if readyItems.isEmpty {
                                    Button(needsOriginal == 1 ? "Share the Original File" : "Share the Original Files") { originals = true }.scaledButton()
                                        .padding(.top, 4)
                                }
                            }
                            if !excluded.breakdown.isEmpty {
                                Text("Left out: \(excluded.breakdown)")
                                    .font(.system(size: Theme.sz(12)))
                                    .foregroundStyle(excluded.failedCount > 0 ? Theme.marigold : .secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let error {
                                Text(error)
                                    .font(.system(size: Theme.sz(12.5)))
                                    .foregroundStyle(Theme.brick)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if !readyItems.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(readyItems.prefix(Self.previewLimit)) { item in
                                    HStack(spacing: 10) {
                                        ShareRowThumb(item: item)
                                        Text(item.filename)
                                            .font(.system(size: Theme.sz(12.5)))
                                            .lineLimit(2)
                                            .truncationMode(.middle)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 4)
                                    }
                                    .help(item.path)
                                }
                                if readyItems.count > Self.previewLimit {
                                    Text("+ \((readyItems.count - Self.previewLimit).formatted()) more")
                                        .font(.system(size: Theme.sz(12), weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.top, 2)
                                }
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    doneButton
                    Spacer(minLength: 8)
                    shareButton
                }
                FlowLayout(spacing: 10) {
                    doneButton
                    shareButton
                }
            }
        }
        .padding(22)
        .frame(minWidth: 440, idealWidth: 520, maxWidth: 640, minHeight: 300, idealHeight: 440)
        .task(id: originals) {
            preparing = true
            readyItems = []
            excluded = ExclusionSummary()
            error = nil
            let original = originals, target = directory, totalRequested = paths.count
            let records = await store.reader.records(paths)
            guard !Task.isCancelled else { return }
            do {
                // Each run writes into its own subfolder and is cancelled when the toggle flips again,
                // so an earlier run can never overwrite or delete the files of a newer one.
                let runDir = target.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let work = Task.detached(priority: .userInitiated) { () -> ([ReadyItem], ExclusionSummary) in
                    let fm = FileManager.default
                    if fm.fileExists(atPath: target.path),
                       let oldFiles = try? fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil) {
                        for u in oldFiles { try? fm.removeItem(at: u) }
                    }
                    if !original {
                        try fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                        try fm.createDirectory(at: runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    }
                    var ready: [ReadyItem] = []
                    var summary = ExclusionSummary()
                    summary.offlineOrMissingCount = max(0, totalRequested - records.count)
                    var photoIndex = 1
                    for r in records {
                        if Task.isCancelled { break }
                        if r.sensitive == true {
                            summary.privateCount += 1
                            continue
                        }
                        if r.unit != nil {
                            summary.folderCount += 1
                            continue
                        }
                        if r.movedTo != nil || r.missing == true || !fm.fileExists(atPath: r.path) {
                            summary.offlineOrMissingCount += 1
                            continue
                        }
                        if original {
                            ready.append(ReadyItem(id: r.path, path: r.path, filename: r.filename,
                                                   sha: r.sha256, kind: r.kind, url: URL(fileURLWithPath: r.path)))
                        } else if r.kind == .photo {
                            let url = runDir.appendingPathComponent("Photo-\(photoIndex).jpg")
                            photoIndex += 1
                            do {
                                try autoreleasepool { try SharePrivacy.writePhoto(r, to: url) }
                                ready.append(ReadyItem(id: r.path, path: r.path, filename: r.filename,
                                                       sha: r.sha256, kind: r.kind, url: url))
                            } catch {
                                try? fm.removeItem(at: url)
                                summary.failedCount += 1
                            }
                        } else if r.kind == .video {
                            summary.videoCount += 1
                        } else {
                            summary.otherCount += 1
                        }
                    }
                    return (ready, summary)
                }
                let outcome = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                readyItems = outcome.0
                excluded = outcome.1
            } catch {
                self.error = error.localizedDescription
            }
            preparing = false
        }
        .onDisappear {
            // macOS sharing extensions may continue reading after the picker closes.
            let target = directory
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(600))
                try? FileManager.default.removeItem(at: target)
            }
        }
    }

    private var doneButton: some View {
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private var shareButton: some View {
        if !readyItems.isEmpty && !preparing {
            ShareLink(items: readyItems.map(\.url)) { Label("Choose How to Share…", systemImage: "square.and.arrow.up") }
                .mainButton()
        }
    }

    private struct ShareRowThumb: View {
        let item: ReadyItem
        @State private var image: NSImage?
        var body: some View {
            ZStack {
                Color.primary.opacity(0.06)
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: item.kind.symbol)
                        .font(.system(size: Theme.sz(13)))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .task(id: item.path) {
                image = await ThumbnailStore.shared.thumbnail(path: item.path, sha: item.sha, kind: item.kind, size: 120)
            }
        }
    }
}
