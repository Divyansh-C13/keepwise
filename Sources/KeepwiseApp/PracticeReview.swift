import SwiftUI
import KeepwiseCore

/// A self-contained walkthrough. Its illustrations and choices never touch the library.
struct PracticeReview: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var answers: [Answer] = []

    private enum Answer: String, CaseIterable {
        case keep = "Keep"
        case skip = "Skip"
        case cleanup = "Mark for Cleanup"

        var icon: String {
            switch self {
            case .keep: "checkmark"
            case .skip: "forward.end"
            case .cleanup: "archivebox"
            }
        }

        var shortcutHint: String {
            switch self {
            case .keep: "K"
            case .skip: "→"
            case .cleanup: "J"
            }
        }

        var explanation: String {
            switch self {
            case .keep: "Keep (K) saves your choice."
            case .skip: "Skip (→) leaves the item unchanged. In full Review, press R for Decide Later or → to skip."
            case .cleanup: "Mark for Cleanup (J) adds a label. Moving files takes a separate step."
            }
        }
    }

    private static let samples = [
        ("A morning in the mountains", "Try Keep (K) for a favorite, or choose any label below."),
        ("An evening on the lake", "Unsure? Press → to Skip without changing (or R for Decide Later in full Review). Try ⌘Z to Undo."),
        ("A blurry second shot", "Mark for Cleanup (J) flags a photo for later. It stays where it is.")
    ]

    private static func fill(_ action: Answer) -> Color {
        switch action {
        case .keep: Verdict.keep.buttonFill
        case .skip: Verdict.document.buttonFill
        default: Verdict.junk.buttonFill
        }
    }

    private func choose(_ action: Answer) {
        guard answers.count < Self.samples.count else { return }
        answers.append(action)
        if answers.count < Self.samples.count {
            let next = Self.samples[answers.count]
            VoiceOver.announce("\(action.rawValue). Sample \(answers.count + 1) of \(Self.samples.count): \(next.0)")
        } else {
            VoiceOver.announce("\(action.rawValue). Practice complete.")
        }
    }

    private func undoLast() {
        guard let removed = answers.popLast() else { return }
        let step = answers.count
        VoiceOver.announce("Undid \(removed.rawValue). Sample \(step + 1) of \(Self.samples.count): \(Self.samples[step].0)")
    }

    private var controls: some View {
        FlowLayout(spacing: 8) {
            Button { undoLast() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command).disabled(answers.isEmpty)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .background { practiceKeys }
    }

    /// Letter and arrow keys live here, on views that stay put for the whole session. Shortcuts attached to the
    /// per-card buttons stopped responding once the first card was replaced.
    private var practiceKeys: some View {
        Group {
            Button("") { chooseFromKeyboard(.keep) }.keyboardShortcut("k", modifiers: [])
            Button("") { chooseFromKeyboard(.skip) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { chooseFromKeyboard(.skip) }.keyboardShortcut("r", modifiers: [])
            Button("") { chooseFromKeyboard(.skip) }.keyboardShortcut("s", modifiers: [])
            Button("") { chooseFromKeyboard(.cleanup) }.keyboardShortcut("j", modifiers: [])
            Button("") { undoLast() }.keyboardShortcut(.leftArrow, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func chooseFromKeyboard(_ action: Answer) {
        guard answers.count < Self.samples.count else { return }
        choose(action)
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Practice Review").font(Theme.caption(21, weight: .bold))
                    Spacer(minLength: 12)
                    controls
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Practice Review").font(Theme.caption(21, weight: .bold))
                    controls
                }
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(spacing: 14) {
                    Text("Sample pictures only. Your library stays untouched.")
                        .foregroundStyle(.secondary)
                    if answers.count < Self.samples.count {
                        let step = answers.count
                        let sample = Self.samples[step]
                        PracticeLandscape(scene: step)
                            .frame(height: 190)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(alignment: .topLeading) {
                                Text("\(step + 1) of \(Self.samples.count)")
                                    .font(Theme.data).padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(.regularMaterial, in: Capsule()).padding(12)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Sample \(step + 1) of \(Self.samples.count)")
                        Text(sample.0).font(Theme.caption(20))
                        Text(sample.1).fixedSize(horizontal: false, vertical: true)
                        FlowLayout(spacing: 10) {
                            ForEach(Answer.allCases, id: \.self) { action in
                                Button { if answers.count == step { choose(action) } } label: {
                                    HStack(spacing: 6) {
                                        Label(action.rawValue, systemImage: action.icon)
                                        if Theme.scale <= 1.5 {
                                            Text(action.shortcutHint)
                                                .font(.system(size: Theme.sz(11), weight: .bold).monospaced())
                                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                                .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                                        }
                                    }
                                    .font(.system(size: Theme.sz(14), weight: .semibold))
                                    .padding(.vertical, 5).padding(.horizontal, 4)
                                }
                                .mainButton(Self.fill(action))
                                .help(action.explanation)
                            }
                        }
                        if let last = answers.last {
                            Text(last.explanation)
                                .font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Image(systemName: "checkmark.seal").font(.system(size: Theme.sz(52))).foregroundStyle(Theme.leaf)
                        Text("Practice complete").font(Theme.caption(24, weight: .bold))
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(answers.indices, id: \.self) { index in
                                let choice = answers[index]
                                Label("\(Self.samples[index].0) · \(choice.rawValue)", systemImage: choice.icon)
                            }
                        }
                        Text(store.totalCount > 0
                             ? "You’re ready to review your library. Close this guide and choose Start Review when you’re ready. You can undo choices during or right after review."
                             : "Close this guide and choose Add Folder to try your own pictures. You can undo choices during or right after review.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") {
                            answers.removeAll()
                            VoiceOver.announce("Restarted practice review. Sample 1 of \(Self.samples.count): \(Self.samples[0].0)")
                        }.buttonStyle(.bordered)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(20)
            }
        }
        .frame(minWidth: 540, idealWidth: 620, minHeight: 430, idealHeight: 500)
    }
}

private struct PracticeLandscape: View {
    let scene: Int
    var body: some View {
        let morning = scene == 0
        ZStack {
            LinearGradient(colors: morning ? [Color(red: 0.39, green: 0.67, blue: 0.88), .mint.opacity(0.32)] :
                                [Color(red: 0.45, green: 0.4, blue: 0.76), .orange],
                           startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                let w = size.width, h = size.height
                let x = w * (morning ? 0.72 : 0.33)
                context.fill(Path(ellipseIn: CGRect(x: x - 29, y: morning ? 32 : 55, width: 58, height: 58)),
                             with: .color(Color(red: 1, green: 0.9, blue: 0.65)))
                for layer in 0..<3 {
                    let base = h * (0.6 + 0.07 * Double(layer))
                    var ridge = Path()
                    ridge.move(to: CGPoint(x: 0, y: h))
                    for n in 0...8 {
                        let height = sin(CGFloat(n * 3 + layer) * 1.13) * (morning ? 38 : 14)
                        ridge.addLine(to: CGPoint(x: w * CGFloat(n) / 8, y: base - height))
                    }
                    ridge.addLine(to: CGPoint(x: w, y: h))
                    ridge.closeSubpath()
                    context.fill(ridge, with: .color(Color(red: 0.09, green: 0.22, blue: 0.35).opacity(0.35 + Double(layer) * 0.25)))
                }
                if !morning {
                    context.fill(Path(CGRect(x: 0, y: h * 0.72, width: w, height: h * 0.28)), with: .color(.indigo))
                    for n in 0..<6 {
                        let width = CGFloat(54 - n * 6)
                        context.fill(Path(roundedRect: CGRect(x: x - width / 2, y: h * 0.73 + CGFloat(n * 8), width: width, height: 3),
                                          cornerRadius: 1.5), with: .color(.orange.opacity(0.8)))
                    }
                }
            }
            .accessibilityHidden(true)
        }
        .blur(radius: scene == 2 ? 8 : 0, opaque: true)
    }
}
