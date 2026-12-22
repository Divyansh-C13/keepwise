import SwiftUI
import AppKit
import Observation
import KeepwiseCore

/// Observable text scale store so changing text size (⌘+ / ⌘− / ⌘0 or Settings) reflows views smoothly
/// WITHOUT destroying sheets, scroll positions or open text fields via `.id(...)`.
@MainActor @Observable
final class TextScaleStore {
    static let shared = TextScaleStore()
    var index: Int {
        didSet {
            let clamped = min(max(index, 0), Theme.textSizes.count - 1)
            if clamped != index { index = clamped; return }
            if UserDefaults.standard.integer(forKey: "textSize") != clamped {
                UserDefaults.standard.set(clamped, forKey: "textSize")
            }
        }
    }
    var scale: CGFloat { Theme.textSizes[min(max(index, 0), Theme.textSizes.count - 1)].scale }

    private init() {
        let saved = UserDefaults.standard.integer(forKey: "textSize")
        self.index = min(max(saved, 0), Theme.textSizes.count - 1)
    }
}

/// Keepwise visual language.
/// Colour palette calibrated for WCAG AA/AAA contrast in both Light and Dark appearances, with high-contrast support.
/// Photo titles are set in New York (Apple's serif) like album captions; data stays in SF with tabular figures.
enum Theme {
    static func dynamic(light: NSColor, dark: NSColor, highContrastLight: NSColor? = nil, highContrastDark: NSColor? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua])
                .map { $0 == .darkAqua || $0 == .accessibilityHighContrastDarkAqua } ?? false
            let hc = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
                .map { $0 == .accessibilityHighContrastAqua || $0 == .accessibilityHighContrastDarkAqua } ?? false
            if isDark { return (hc ? highContrastDark : nil) ?? dark }
            return (hc ? highContrastLight : nil) ?? light
        })
    }
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    // Accessible foreground accents (≥ 5.4:1 on white in Light Mode, ≥ 7:1 on dark panels in Dark Mode).
    static let indigo   = dynamic(light: rgb(0x2E4A94), dark: rgb(0x8BA8F0), highContrastLight: rgb(0x1E3573), highContrastDark: rgb(0xA9C0FF))
    /// Behind white text on main buttons: the accents above are light in Dark Mode, where white on them can't be read.
    static let indigoFill = dynamic(light: rgb(0x2E4A94), dark: rgb(0x4B69C6), highContrastLight: rgb(0x1E3573), highContrastDark: rgb(0x3F5BB4))
    static let marigold = dynamic(light: rgb(0x9A5B00), dark: rgb(0xF4B858), highContrastLight: rgb(0x7A4700), highContrastDark: rgb(0xFFD07A))
    static let leaf     = dynamic(light: rgb(0x23693F), dark: rgb(0x70CC94), highContrastLight: rgb(0x185230), highContrastDark: rgb(0x8EE4B0))
    static let brick    = dynamic(light: rgb(0xA63030), dark: rgb(0xEC7D7D), highContrastLight: rgb(0x8A1F1F), highContrastDark: rgb(0xFFA0A0))
    static let slate    = dynamic(light: rgb(0x3B5B8C), dark: rgb(0x90B0DC), highContrastLight: rgb(0x27426B), highContrastDark: rgb(0xB0CBF2))
    static let mauve    = dynamic(light: rgb(0x6B4794), dark: rgb(0xBE9EE2), highContrastLight: rgb(0x523278), highContrastDark: rgb(0xD5BDF0))
    static let whatsapp = dynamic(light: rgb(0x146E46), dark: rgb(0x54CF96), highContrastLight: rgb(0x0D5434), highContrastDark: rgb(0x78E6B2))

    /// Chart colours, in this order and never cycled. Checked for colour-blind separation between neighbours and for
    /// contrast on `panel` in both appearances; charts using them also have a legend and a table.
    static let series: [Color] = [(0x257DE0, 0x338CED), (0xF47230, 0xE76624), (0x00B894, 0x00A888), (0xF2A600, 0xD28E05), (0xEE7FAC, 0xE24D8B), (0x008A17, 0x0AAC23)]
        .map { dynamic(light: rgb($0.0), dark: rgb($0.1)) }
    static let seriesOther = dynamic(light: rgb(0x8A8D94), dark: rgb(0x85888F))

    /// The "lightbox" surface behind photos: slightly cooler than the window.
    static let lightbox = dynamic(light: rgb(0xEEF0F4), dark: rgb(0x16171B))
    static let panel    = dynamic(light: rgb(0xFFFFFF), dark: rgb(0x1F2025))
    static let hairline = dynamic(light: NSColor.black.withAlphaComponent(0.11),
                                  dark: NSColor.white.withAlphaComponent(0.16),
                                  highContrastLight: NSColor.black.withAlphaComponent(0.28),
                                  highContrastDark: NSColor.white.withAlphaComponent(0.36))

    // Type

    /// Text size chosen in Settings (or with ⌘+ / ⌘−): every font in the app is multiplied by this.
    static let textSizes: [(name: String, scale: CGFloat)] = [("Standard", 1.0), ("Large", 1.15), ("Larger", 1.3), ("Very Large", 1.5), ("Largest", 2.0)]
    @MainActor static var textSizeIndex: Int { TextScaleStore.shared.index }
    @MainActor static var scale: CGFloat { TextScaleStore.shared.scale }
    /// A point size, grown to the chosen text size.
    @MainActor static func sz(_ s: CGFloat) -> CGFloat { (s * scale).rounded() }

    @MainActor static func caption(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: sz(size), weight: weight, design: .serif)
    }
    @MainActor static var label: Font { Font.system(size: sz(11.5), weight: .semibold) }
    @MainActor static var data: Font { Font.system(size: sz(12)).monospacedDigit() }
}

extension Verdict {
    var displayName: String {
        switch self {
        case .keep: "Keep"
        case .review: "Decide Later"
        case .junk: "Cleanup"
        case .document: "Document"
        case .duplicate: "Exact copy"
        }
    }

    /// The name when it is Keepwise's suggestion, or a mix of suggestions and choices: "Decide Later" is only ever yours.
    var suggestionName: String { self == .review ? "Needs a look" : displayName }

    var color: Color {
        switch self {
        case .keep: Theme.leaf
        case .review: Theme.marigold
        case .junk: Theme.brick
        case .document: Theme.slate
        case .duplicate: Theme.mauve
        }
    }

    /// Solid button fill guaranteed ≥ 4.8:1 contrast against white text in both Light and Dark Mode.
    var buttonFill: Color {
        switch self {
        case .keep: Color(nsColor: Theme.rgb(0x1F6B3E))
        case .review: Color(nsColor: Theme.rgb(0x945600))
        case .junk: Color(nsColor: Theme.rgb(0xA42C2C))
        case .document: Color(nsColor: Theme.rgb(0x365585))
        case .duplicate: Color(nsColor: Theme.rgb(0x65428C))
        }
    }

    var symbol: String {
        switch self {
        case .keep: "checkmark"
        case .review: "eye"
        case .junk: "archivebox"
        case .document: "doc.text"
        case .duplicate: "square.on.square"
        }
    }

    /// Plain-language line shown under the inspector title.
    var meaning: String {
        switch self {
        case .keep: "Worth keeping"
        case .review: "Needs a look from you"
        case .junk: "Suggested for cleanup. Check before moving."
        case .document: "A document to file"
        case .duplicate: "Exact copy of another file"
        }
    }
    static let sortOrder: [Verdict] = [.keep, .review, .junk, .document, .duplicate]
}

/// The signature element: one strip showing how the library splits across verdicts.
/// Each segment is a button that filters the library to that verdict (with ≥ 24pt click target and wrapping legend).
struct SortingBar: View {
    @Environment(LibraryStore.self) private var store
    var height: CGFloat = 8
    var showLegend = true

    private struct Part: Identifiable {
        let id: String
        let label: String
        let symbol: String
        let color: Color
        let count: Int
        let filter: LibraryFilter
    }

    private var parts: [Part] {
        var out = Verdict.sortOrder.map {
            Part(id: $0.rawValue, label: $0.suggestionName, symbol: $0.symbol, color: $0.color,
                 count: store.counts[.verdict($0)] ?? 0, filter: .verdict($0))
        }
        out.append(Part(id: "none", label: "No suggestion", symbol: "hourglass", color: Color.secondary.opacity(0.45),
                        count: store.counts[.unanalysed] ?? 0, filter: .unanalysed))
        return out.filter { $0.count > 0 }
    }

    var body: some View {
        let ps = parts
        let total = max(1, ps.reduce(0) { $0 + $1.count })
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let usable = geo.size.width - CGFloat(max(0, ps.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(ps) { p in
                        segment(p, width: max(6, usable * CGFloat(p.count) / CGFloat(total)))
                    }
                }
            }
            .frame(height: max(22, height + 10))
            if showLegend {
                FlowLayout(spacing: 12) { ForEach(ps) { legend($0) } }
                    .font(.system(size: Theme.sz(11.5)))
            }
        }
    }

    private func segment(_ p: Part, width: CGFloat) -> some View {
        let dim = isFiltered && store.filter != p.filter
        return Button { store.filter = p.filter } label: {
            Color.clear
                .frame(width: width, height: max(22, height + 10))
                .overlay {
                    RoundedRectangle(cornerRadius: height / 2)
                        .fill(p.color)
                        .opacity(dim ? 0.35 : 1)
                        .frame(height: height)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(p.label): \(p.count.formatted())")
        .accessibilityLabel("\(p.label), \(p.count.fileCountText)")
    }

    private func legend(_ p: Part) -> some View {
        let active = store.filter == p.filter
        return Button { store.filter = p.filter } label: {
            HStack(spacing: 5) {
                Image(systemName: p.symbol).font(.system(size: Theme.sz(9.5), weight: .bold)).foregroundStyle(p.color)
                Text(p.label).foregroundStyle(active ? .primary : .secondary).fontWeight(active ? .semibold : .regular)
                Text(p.count.formatted()).monospacedDigit().foregroundStyle(.primary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var isFiltered: Bool {
        switch store.filter { case .verdict, .unanalysed: true; default: false }
    }
}

/// Small verdict chip used in the inspector and review screen.
struct VerdictPill: View {
    let verdict: Verdict
    /// Whether it is the person's own choice rather than a suggestion.
    var chosen = true
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: verdict.symbol).font(.system(size: Theme.sz(10), weight: .bold))
            Text(chosen ? verdict.displayName : verdict.suggestionName)
        }
        .font(.system(size: Theme.sz(11.5), weight: .semibold))
        .foregroundStyle(verdict.color)
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(verdict.color.opacity(0.14), in: Capsule())
    }
}

struct Tag: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text).font(.system(size: Theme.sz(11.5)))
            .foregroundStyle(color == .secondary ? Color.primary.opacity(0.85) : color)
            .padding(.horizontal, 8).padding(.vertical, 3.5)
            .background((color == .secondary ? Color.primary.opacity(0.07) : color.opacity(0.14)), in: Capsule())
    }
}

/// Equal buttons in tidy rows.
struct EvenRows: Layout {
    var spacing: CGFloat = 6

    /// Everything on one line if it fits, else in two equal columns, else one below the other: never three and a leftover.
    private func columns(_ width: CGFloat, _ subviews: Subviews) -> Int {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return [subviews.count, 2].first { $0 > 0 && CGFloat($0) * widest + CGFloat($0 - 1) * spacing <= width } ?? 1
    }
    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (cell: CGFloat, count: Int, heights: [CGFloat]) {
        let n = columns(width, subviews), cell = max(0, (width - CGFloat(n - 1) * spacing) / CGFloat(n))
        let heights = stride(from: 0, to: subviews.count, by: n).map { start in
            subviews[start..<min(start + n, subviews.count)].map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
        }
        return (cell, n, heights)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? (natural + spacing) * CGFloat(subviews.count) - spacing
        let heights = rows(width, subviews).heights
        return CGSize(width: max(0, width), height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = rows(bounds.width, subviews)
        var y = bounds.minY
        for (row, height) in r.heights.enumerated() {
            for column in 0..<r.count where row * r.count + column < subviews.count {
                subviews[row * r.count + column].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (r.cell + spacing), y: y),
                                                       proposal: ProposedViewSize(width: r.cell, height: height))
            }
            y += height + spacing
        }
    }
}

/// Wrapping layout for tags and legends.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    /// Items grouped into lines, each line centred on its tallest item so buttons, chips and links sit level.
    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [(items: [(index: Int, x: CGFloat, size: CGSize)], height: CGFloat)] {
        var out: [(items: [(index: Int, x: CGFloat, size: CGSize)], height: CGFloat)] = []
        var x: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            let size = s.sizeThatFits(.unspecified)
            if out.isEmpty || (x > 0 && x + size.width > width) { out.append((items: [], height: 0)); x = 0 }
            out[out.count - 1].items.append((index: i, x: x, size: size))
            out[out.count - 1].height = max(out[out.count - 1].height, size.height)
            x += size.width + spacing
        }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let all = lines(width, subviews)
        let widest = all.compactMap { $0.items.last.map { $0.x + $0.size.width } }.max() ?? 0
        return CGSize(width: min(widest, width), height: all.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, all.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: y + (line.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
            }
            y += line.height + spacing
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    /// "Connaught Place, New Delhi, DL, India" → "Connaught Place, New Delhi"
    var shortPlace: String {
        let c = components(separatedBy: ", ")
        return c.count >= 4 ? [c[0], c[c.count - 3]].joined(separator: ", ") : c.prefix(2).joined(separator: ", ")
    }
    /// "gemma-4-26b-a4b-it@acct1" → "Gemma 4 26B"
    var friendlyModel: String {
        let id = components(separatedBy: "@").first ?? self
        let names = ["gemini-decision-2": "Gemini Decision 2", "gemini-decision-1": "Gemini Decision 1", "gemma-4-31b-it": "Gemma 4 31B", "gemma-4-26b-a4b-it": "Gemma 4 26B",
                     "gemini-3.5-flash-lite": "Gemini 3.5 Flash Lite", "gemini-3.1-flash-lite": "Gemini 3.1 Flash Lite",
                     "gemini-embedding-2": "Gemini Embedding 2"]
        if let n = names[id] { return n }
        if let c = ClaudeModels.info(id)?.name { return c }
        return id
    }
}

extension MediaRecord {
    /// Plain-language explanation of the AI verdict, built from the stored decision probabilities.
    var verdictExplanation: String? {
        if let p = folderPurpose, (ai?.decision != nil ? ai?.verdictReasons : autoReasons)?.first?.hasPrefix("in a folder you marked") == true {
            return p == .downloads ? "Suggested for cleanup because you marked this folder “\(p.title)” and nobody was found in the picture."
                : "Kept because you marked this folder “\(p.title)”."
        }
        if !kind.isVisualMedia {
            var reasons = ai?.decision != nil ? (ai?.verdictReasons ?? []) : (autoReasons ?? [])
            reasons = reasons.filter { !$0.hasPrefix("“") }
            guard !reasons.isEmpty else { return nil }
            let s = reasons.joined(separator: "; ")
            return s.prefix(1).uppercased() + s.dropFirst() + "."
        }
        guard let ai, let d = ai.decision, let keep = d.keep else { return nil }
        func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
        let camera = heuristics?.cameraOriginal == true
        let wa = (heuristics?.whatsapp.score ?? 0) >= 0.5
        let who = (protectedBy ?? []).joined(separator: ", ")
        if ai.verdictReasons.contains(where: { $0.contains("is protected, so asking") }) {
            let why = ai.verdictReasons.first ?? ""
            return "This would be moved to Cleanup (\(why)), but \(who) is protected, so it's your call."
        }
        if ai.verdictReasons.contains(where: { $0.hasPrefix("kept because") }) {
            return "Kept because \(who) is protected, even though it was suggested for cleanup (\(ai.verdictReasons.first ?? ""))."
        }
        if ai.verdict == .junk, ai.verdictReasons.first?.hasPrefix("blurry") == true {
            return "Blurry, and the AI rates the shot poorly. Nobody recognisable is lost."
        }
        if ai.verdict == .review, ai.verdictReasons.first == "blurry, but people are in it" {
            return "Blurry, but there are people in it, so it's your call."
        }
        switch ai.verdict {
        case .document:
            return "Looks like an important document (\(pct(d.importantDocument ?? 0)))."
        case .junk:
            if let a = d.accidental, a >= 0.7 { return "Looks taken by accident (\(pct(a)))." }
            var s = "Only \(pct(keep)) likely to be worth keeping"
            if let f = d.forwarded, f >= 0.5 { s += ", and it looks forwarded rather than your own (\(pct(f)))" }
            return s + (wa ? ". Received on WhatsApp." : ".")
        case .review:
            if keep <= 0.3, camera { return "The AI leans towards moving this to Cleanup (\(pct(keep)) worth keeping), but it's an original camera photo with people in it, so it's your call." }
            if let f = d.forwarded, f >= 0.6 { return "\(pct(keep)) worth keeping, but it also looks forwarded (\(pct(f))). Worth a quick look." }
            return "The AI isn't sure: \(pct(keep)) likely to be worth keeping."
        case .keep:
            var s = "The AI is \(pct(keep)) sure this is worth keeping"
            if camera { s += ". An original camera photo" }
            else if wa { s += ". Received on WhatsApp" }
            return s + "."
        default:
            return nil
        }
    }
}

/// Applies the chosen text size to a whole window or sheet without destroying view state.
struct TextSizeRoot: ViewModifier {
    private var textScale = TextScaleStore.shared
    func body(content: Content) -> some View {
        content
            .font(.system(size: Theme.sz(13)))
            .controlSize(textScale.index >= 2 ? .large : .regular)
    }
}

extension View {
    func textSizeRoot() -> some View { modifier(TextSizeRoot()) }

    /// macOS's native buttons keep their size whatever text size is chosen. Above Standard this swaps in a
    /// drawn style that grows with the text; at Standard it keeps the native look.
    func scaledButton(_ size: CGFloat = 13, weight: Font.Weight = .medium, prominent: Bool = false) -> some View {
        modifier(ScaledButton(size: size, weight: weight, prominent: prominent))
    }
}

extension View {
    /// The main button of a screen: white text on a fill dark enough to read it in Light and Dark Mode (≥ 5:1).
    func mainButton(_ fill: Color = Theme.indigoFill) -> some View {
        buttonStyle(.borderedProminent).tint(fill)
    }

    /// The accent for a whole window: light enough to read as text, with ticks on a fill dark enough to see them.
    func appTint() -> some View { tint(Theme.indigo).toggleStyle(ReadableToggle()) }

    /// For a DisclosureGroup or the page around it (not a sidebar: its sections would take the style too).
    func opensFromTitle() -> some View { disclosureGroupStyle(TitleDisclosure()) }

    /// A coloured backing for white text or symbols: always the accent's Light Mode shade, which white can be read on.
    func solidBackground(_ color: Color, in shape: some Shape) -> some View {
        background { shape.fill(color).environment(\.colorScheme, .light) }
    }
}

/// Fold-outs open from anywhere on their title, not only from the small arrow.
private struct TitleDisclosure: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { configuration.isExpanded.toggle() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").font(.system(size: Theme.sz(10), weight: .semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0)).accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(configuration.isExpanded ? "Open" : "Closed")
            if configuration.isExpanded { configuration.content.frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

private struct ReadableToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Toggle(configuration).tint(Theme.indigoFill) }
}

struct ScaledButton: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let prominent: Bool
    private var textScale = TextScaleStore.shared
    init(size: CGFloat, weight: Font.Weight, prominent: Bool) { self.size = size; self.weight = weight; self.prominent = prominent }
    func body(content: Content) -> some View {
        if textScale.scale > 1 {
            content.buttonStyle(ScaledButtonStyle(prominent: prominent,
                                                  font: .system(size: (size * textScale.scale).rounded(), weight: weight)))
        } else if prominent {
            content.mainButton()
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// A plain drawn button used above Standard text size: unlike the native bordered styles it takes the scaled font.
struct ScaledButtonStyle: ButtonStyle {
    let prominent: Bool
    let font: Font
    func makeBody(configuration: Configuration) -> some View { ScaledButtonBody(configuration: configuration, prominent: prominent, font: font) }

    struct ScaledButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        let font: Font
        @Environment(\.isEnabled) private var isEnabled
        var body: some View {
            configuration.label
                .font(font)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(prominent ? Theme.indigoFill : Color.primary.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

extension NSAlert {
    /// Asks on the window it belongs to, so the rest of the app keeps running; a floating alert only if no window is open.
    @MainActor func answer() async -> NSApplication.ModalResponse {
        guard let window = NSApp.libraryWindow, window.attachedSheet == nil else { return runModal() }
        return await beginSheetModal(for: window)
    }
}

@MainActor
enum TextSize {
    static func change(by d: Int) {
        TextScaleStore.shared.index = min(max(TextScaleStore.shared.index + d, 0), Theme.textSizes.count - 1)
    }
    static func reset() { TextScaleStore.shared.index = 0 }
}

extension NSApplication {
    /// The main Keepwise window, whichever window is in front.
    var libraryWindow: NSWindow? { windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible } ?? mainWindow ?? keyWindow }
}

extension Int {
    var fileCountText: String { self == 1 ? "1 file" : "\(formatted()) files" }
}

enum VoiceOver {
    @MainActor static func announce(_ message: String) {
        guard !message.isEmpty else { return }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )
    }
}
