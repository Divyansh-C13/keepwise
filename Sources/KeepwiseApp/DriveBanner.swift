import SwiftUI
import AppKit
import KeepwiseCore

struct DriveBanner: View {
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @State private var offline = Set<String>()
    @State private var returned = Set<String>()

    var body: some View {
        VStack(spacing: 0) {
            ForEach(offline.union(returned).sorted(), id: \.self) { path in
                let isOffline = offline.contains(path)
                let browsing = store.folderSelection.shownOffline.contains(path)
                let driveLabel = Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "externaldrive")
                    .lineLimit(1).help(path)
                let statusText = Text(isOffline
                                      ? (browsing ? "Not connected. Showing saved previews." : "Not connected, so its files are hidden for now.")
                                      : "Connected again. Some of its files were missing last time.")
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        driveLabel
                        statusText
                        if isOffline {
                            Button(browsing ? "Hide Previews" : "Browse Previews") { togglePreview(path, browsing: browsing) }
                            Spacer(minLength: 8)
                            Button("Check Again") { Task { await refresh() } }
                        } else {
                            Spacer(minLength: 8)
                            Button("Look for Them") { reconnect(path) }.disabled(jobs.running)
                            Button("Dismiss") { dismissReturned(path) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        FlowLayout(spacing: 8) {
                            driveLabel
                            statusText
                        }
                        FlowLayout(spacing: 8) {
                            if isOffline {
                                Button(browsing ? "Hide Previews" : "Browse Previews") { togglePreview(path, browsing: browsing) }
                                Button("Check Again") { Task { await refresh() } }
                            } else {
                                Button("Look for Them") { reconnect(path) }.disabled(jobs.running)
                                Button("Dismiss") { dismissReturned(path) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Theme.marigold.opacity(0.12))
            }
        }
        .task { await refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in Task { await refresh() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in Task { await refresh() } }
    }

    private func togglePreview(_ path: String, browsing: Bool) {
        store.toggleFolderTick(path)
        if !browsing { store.scopeFolder = nil; store.filter = .all }
    }

    private func dismissReturned(_ path: String) {
        returned.remove(path)
        UserDefaults.standard.set(Array(offline.union(returned)), forKey: "offline." + store.db.url.path)
    }

    private func refresh() async {
        let volInfo = await store.counter.volumeStatus()
        let mounted = await Task.detached(priority: .utility) { DriveRecovery.mounted() }.value
        let known = volInfo.all
        let key = "offline." + store.db.url.path
        let previous = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        returned.formUnion(previous.intersection(mounted))
        // Also surface mounted drives that still have missing=1 rows waiting to be reconnected.
        returned.formUnion(volInfo.missing.intersection(mounted))
        returned.formIntersection(known.intersection(mounted))
        offline = known.subtracting(mounted)
        if !known.isEmpty { UserDefaults.standard.set(Array(offline.union(returned)), forKey: key) }
        store.refreshDrives()
    }

    private func reconnect(_ root: String) {
        let label = URL(fileURLWithPath: root).lastPathComponent
        jobs.runWithOutcome(title: "Checking \(label)", store: store) { progress in
            let result = try DriveRecovery.reconnect(root, db: Database()) { done, total in
                progress(done, total, label)
            }
            await ThumbnailStore.shared.forgetFailures()
            await MainActor.run {
                returned.remove(root)
                UserDefaults.standard.set(Array(offline.union(returned)), forKey: "offline." + store.db.url.path)
            }
            let message = "\(result.restored) matched again, \(result.unresolved) still missing or changed. Add the folder again to read changed files."
            let outcome: JobOutcome = result.unresolved > 0 ? .attention : .complete
            let warnings = result.unresolved > 0
                ? ["\(result.unresolved.fileCountText) on \(label) are still missing or changed. Add the folder again to read changed files."]
                : []
            return (message, outcome, warnings)
        }
    }
}
