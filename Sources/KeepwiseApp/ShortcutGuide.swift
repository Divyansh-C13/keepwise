import SwiftUI
import AppKit

private struct ShortcutGuide: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("simpleControls") private var simple = false
    let together: Bool
    let comparison: Bool
    var onDismiss: (() -> Void)? = nil

    private var sections: [(String, [(String, String)])] {
        let zoom = ("Image zoom", [
            ("Zoom in / out", "= / −"),
            ("Fit to window", "0"),
            ("Toggle zoom", "Double-click"),
            ("Move around a zoomed image", "Drag or ⌥ + arrows")
        ])
        if comparison {
            return [zoom, ("Compare", [
                ("Undo Keep", "⌘ Z"),
                ("Close comparison", "Esc")
            ])]
        }
        if together {
            return [("Review Together", [
                ("Keep / Skip", "K / S"),
                ("Previous / Skip", "← / →"),
                ("Undo last decision", "⌘ Z"),
                ("Finish review", "Esc")
            ]), zoom]
        }
        return [
            ("Library", [
                ("Add folder", "⌘ O"),
                ("Check for new files", "⌘ R"),
                ("Check with AI", "⇧ ⌘ R"),
                ("Home, All Files, To Review…", "⌘ 1 to ⌘ 8"),
                ("Search", "⌘ F"),
                ("Export list as a spreadsheet", "⌘ E"),
                ("Show or hide details panel", "⌥ ⌘ I"),
                ("Bigger / smaller text", "⌘ + / ⌘ −"),
                ("Standard text size", "⌘ 0"),
                ("Keyboard shortcuts guide", "⇧ ⌘ /  or  ?")
            ]),
            ("Grid & Selection", [
                ("Move selection", "Arrow keys"),
                ("Extend selection", "Shift + arrows  or  ⇧-click"),
                ("Add / remove one item", "⌘-click"),
                ("Select all loaded items", "⌘ A"),
                ("Quick Look preview", "Space"),
                ("Open file", "Return  or  Double-click"),
                ("Keep / Mark for Cleanup / Decide Later / Document", "⌘ K / ⌘ J / ⌘ U / ⇧ ⌘ D"),
                ("Undo choice", "⌘ Z")
            ]),
            ("Review", [
                simple ? ("Keep / Skip / Mark for Cleanup", "K / S / J") : ("Keep / Decide Later / Mark for Cleanup / Document", "K / R / J / D"),
                ("Previous / Skip", "← / →"),
                ("Compare similar shots", "C"),
                ("Open in default app", "O"),
                ("Undo last decision", "⌘ Z"),
                ("Finish review", "Esc")
            ]),
            zoom
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Keyboard Shortcuts").font(Theme.caption(22, weight: .bold))
                    Spacer(minLength: 8)
                    doneButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Keyboard Shortcuts").font(Theme.caption(22, weight: .bold))
                    doneButton
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sections, id: \.0) { title, rows in
                        Text(title).font(Theme.caption(17)).foregroundStyle(Theme.indigo)
                        ForEach(rows, id: \.0) { name, keys in
                            let layout = Theme.scale >= 1.5
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                : AnyLayout(HStackLayout(spacing: 8))
                            layout {
                                Text(name).fixedSize(horizontal: false, vertical: true)
                                if Theme.scale < 1.5 { Spacer() }
                                Text(keys).fontDesign(.monospaced).padding(.horizontal, 8).padding(.vertical, 3)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Divider()
                    }
                }
            }
            Text("Press ? outside a text field to open this guide anytime.").foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(minWidth: 540, idealWidth: 580, minHeight: 460, idealHeight: 540)
    }

    private var doneButton: some View {
        Button("Done") {
            if let onDismiss { onDismiss() } else { dismiss() }
        }.keyboardShortcut(.cancelAction)
    }
}

@MainActor
private enum ShortcutHostState {
    static var activeSheetHostCount = 0
}

/// Non-blocking floating panel so ⇧⌘/ and ? still open Keyboard Shortcuts cleanly
/// when another modal sheet (such as Practice Review or Cleanup Preview) or secondary window is active.
@MainActor
private final class ShortcutGuidePanel {
    static let shared = ShortcutGuidePanel()
    private var panel: NSPanel?

    func toggle(together: Bool = false, comparison: Bool = false) {
        if let panel, panel.isVisible {
            panel.close()
            return
        }
        show(together: together, comparison: comparison)
    }

    func show(together: Bool = false, comparison: Bool = false) {
        let p = panel ?? makePanel()
        panel = p
        let hosting = NSHostingController(
            rootView: ShortcutGuide(together: together, comparison: comparison, onDismiss: { [weak p] in p?.close() })
                .textSizeRoot()
        )
        p.contentViewController = hosting
        p.setContentSize(NSSize(width: 580, height: 540))
        if let anchor = NSApp.keyWindow ?? NSApp.mainWindow {
            let f = anchor.frame
            let size = p.frame.size
            let origin = NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2)
            p.setFrameOrigin(origin)
        } else {
            p.center()
        }
        p.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.close()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 540),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        p.title = "Keyboard Shortcuts"
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = false
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return p
    }
}

private struct ShortcutHost: ViewModifier {
    let inReview: Bool
    let together: Bool
    let comparison: Bool
    @State private var showing = false
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if inReview { ShortcutHostState.activeSheetHostCount += 1 }
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard event.characters == "?", event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                              let window = event.window, window.isKeyWindow,
                              !(window.firstResponder is NSTextView),
                              !showing else { return false }
                        if inReview {
                            guard window.sheetParent != nil else { return false }
                            showing = true
                            return true
                        } else {
                            guard ShortcutHostState.activeSheetHostCount == 0 else { return false }
                            if window == NSApp.mainWindow && window.sheetParent == nil {
                                showing = true
                                return true
                            }
                            if window.sheetParent != nil {
                                ShortcutGuidePanel.shared.toggle()
                                return true
                            }
                            return false
                        }
                    }
                    return handled ? nil : event
                }
            }
            .onDisappear {
                if inReview { ShortcutHostState.activeSheetHostCount = max(0, ShortcutHostState.activeSheetHostCount - 1) }
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: .shortcutGuide)) { _ in
                if inReview {
                    showing.toggle()
                } else if ShortcutHostState.activeSheetHostCount == 0 {
                    let key = NSApp.keyWindow
                    if key == NSApp.mainWindow && key?.sheetParent == nil {
                        ShortcutGuidePanel.shared.close()
                        showing.toggle()
                    } else {
                        ShortcutGuidePanel.shared.toggle()
                    }
                }
            }
            .sheet(isPresented: $showing) { ShortcutGuide(together: together, comparison: comparison).textSizeRoot() }
    }
}

extension View {
    func shortcutGuide(inReview: Bool = false, together: Bool = false, comparison: Bool = false) -> some View {
        modifier(ShortcutHost(inReview: inReview, together: together, comparison: comparison))
    }
}
