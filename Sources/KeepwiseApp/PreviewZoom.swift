import SwiftUI

/// Shared across comparison cards. Dragging one photo moves the others by the same
/// fraction of their fitted width and height, even for different image dimensions.
struct PreviewZoom {
    var scale: CGFloat = 1
    var offset = CGSize.zero

    mutating func set(_ value: CGFloat) {
        let next = min(4, max(1, value))
        let ratio = next / scale
        scale = next
        pan(to: CGSize(width: offset.width * ratio, height: offset.height * ratio))
    }

    mutating func pan(to value: CGSize) {
        let limit = (scale - 1) / 2
        offset = CGSize(width: min(limit, max(-limit, value.width)), height: min(limit, max(-limit, value.height)))
    }
}

struct ZoomControls: View {
    /// Off where text fields share the window: bare keys would be stolen from typing.
    var keyboardShortcuts = true
    @Binding var zoom: PreviewZoom

    private func setZoom(_ value: CGFloat) {
        let before = zoom.scale
        zoom.set(value)
        if zoom.scale != before {
            VoiceOver.announce("Zoom \(Int((zoom.scale * 100).rounded()))%")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { setZoom(zoom.scale - 0.5) } label: { Label("Zoom out", systemImage: "minus.magnifyingglass") }
                .labelStyle(.iconOnly).keyboardShortcut(keyboardShortcuts ? KeyboardShortcut("-", modifiers: []) : nil).disabled(zoom.scale <= 1)
                .help(keyboardShortcuts ? "Zoom out (−)" : "Zoom out")
            Button { setZoom(1) } label: {
                Text(zoom.scale == 1 ? "Fit" : "\(Int((zoom.scale * 100).rounded()))%")
                    .monospacedDigit().frame(minWidth: Theme.sz(36))
            }
            .keyboardShortcut(keyboardShortcuts ? KeyboardShortcut("0", modifiers: []) : nil).accessibilityLabel("Fit image to window")
            .accessibilityValue("\(Int((zoom.scale * 100).rounded())) percent").help(keyboardShortcuts ? "Fit image (0)" : "Fit image")
            Button { setZoom(zoom.scale + 0.5) } label: { Label("Zoom in", systemImage: "plus.magnifyingglass") }
                .labelStyle(.iconOnly).keyboardShortcut(keyboardShortcuts ? KeyboardShortcut("=", modifiers: []) : nil).disabled(zoom.scale >= 4)
                .help(keyboardShortcuts ? "Zoom in (=)" : "Zoom in")
        }
        .buttonStyle(.bordered)
        .background {
            if keyboardShortcuts, zoom.scale > 1 {
                Group {
                    panButton(.leftArrow, x: 1, y: 0)
                    panButton(.rightArrow, x: -1, y: 0)
                    panButton(.upArrow, x: 0, y: 1)
                    panButton(.downArrow, x: 0, y: -1)
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private func panButton(_ key: KeyEquivalent, x: CGFloat, y: CGFloat) -> some View {
        Button("") {
            zoom.pan(to: CGSize(width: zoom.offset.width + x * 0.15, height: zoom.offset.height + y * 0.15))
        }
        .keyboardShortcut(key, modifiers: .option)
    }
}

struct ZoomablePreview: View {
    let image: NSImage
    let label: String
    @Binding var zoom: PreviewZoom
    @State private var pinchStart: CGFloat?
    @State private var dragStart: CGSize?

    var body: some View {
        GeometryReader { proxy in
            let size = image.size
            let fit = min(proxy.size.width / max(size.width, 1), proxy.size.height / max(size.height, 1))
            let width = max(size.width * fit, 1), height = max(size.height * fit, 1)
            Image(nsImage: image).resizable().scaledToFit()
                .scaleEffect(zoom.scale)
                .offset(x: zoom.offset.width * width, y: zoom.offset.height * height)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .accessibilityLabel(label)
                .onTapGesture(count: 2) {
                    let before = zoom.scale
                    zoom.set(zoom.scale > 1 ? 1 : 2)
                    if zoom.scale != before {
                        VoiceOver.announce("Zoom \(Int((zoom.scale * 100).rounded()))%")
                    }
                }
                .gesture(MagnificationGesture()
                    .onChanged { value in
                        if pinchStart == nil { pinchStart = zoom.scale }
                        zoom.set((pinchStart ?? 1) * value)
                    }
                    .onEnded { _ in
                        let start = pinchStart
                        pinchStart = nil
                        if let start, zoom.scale != start {
                            VoiceOver.announce("Zoom \(Int((zoom.scale * 100).rounded()))%")
                        }
                    })
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { event in
                        if dragStart == nil { dragStart = zoom.offset }
                        guard let dragStart else { return }
                        zoom.pan(to: CGSize(width: dragStart.width + event.translation.width / width,
                                            height: dragStart.height + event.translation.height / height))
                    }
                    .onEnded { _ in dragStart = nil }, including: zoom.scale > 1 ? .all : .subviews)
        }
        .clipped()
    }
}
