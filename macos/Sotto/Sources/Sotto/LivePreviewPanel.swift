import AppKit
import OSLog
import SottoCore
import SwiftUI

private final class LivePreviewOverlayPanel: NSPanel {
    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Click-through floating caption pill anchored above the active text caret
/// (with mouse cursor fallback). Keeps a fixed panel frame with `sizingOptions = []`
/// so text updates never resize or shift the window.
@MainActor
final class LivePreviewController {
    @MainActor
    final class ViewModel: ObservableObject {
        @Published var tokens: [LiveTranscriptToken] = []
        @Published var isVisible = false
        @Published var isFinalizing = false
        @Published var alignBottom = true
    }

    static let canvasSize = CGSize(width: 460, height: 180)
    private static let logger = Logger(subsystem: "dev.chauveau.sotto", category: "LivePreview")

    private let viewModel = ViewModel()
    private let panel: LivePreviewOverlayPanel
    private let hosting: NSHostingView<LivePreviewBubble>

    init() {
        let p = LivePreviewOverlayPanel(size: Self.canvasSize)
        let h = NSHostingView(rootView: LivePreviewBubble(model: viewModel))
        // Prevent SwiftUI from pushing intrinsic min/max sizes back to NSWindow,
        // which otherwise causes AppKit to resize and shift the panel downward.
        h.sizingOptions = []
        h.frame = CGRect(origin: .zero, size: Self.canvasSize)
        h.autoresizingMask = [.width, .height]
        p.contentView = h

        self.panel = p
        self.hosting = h
    }

    func showListening(caretRect: CGRect?) {
        let anchor: CGRect
        let anchorSource: String
        if let caretRect {
            anchor = caretRect
            anchorSource = "caret"
        } else {
            let mouse = NSEvent.mouseLocation
            anchor = CGRect(x: mouse.x, y: mouse.y, width: 2, height: 18)
            anchorSource = "mouse"
        }

        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.canvasSize
        let pad: CGFloat = 14
        let gap: CGFloat = 10

        var x = anchor.midX - size.width / 2
        x = max(visible.minX + pad, min(x, visible.maxX - size.width - pad))

        let roomAbove = visible.maxY - (anchor.maxY + gap)
        let y: CGFloat
        if roomAbove >= 110 {
            viewModel.alignBottom = true
            y = anchor.maxY + gap
        } else {
            viewModel.alignBottom = false
            y = max(visible.minY + pad, anchor.minY - gap - size.height)
        }

        viewModel.tokens = []
        viewModel.isFinalizing = false
        viewModel.isVisible = true

        let frame = CGRect(x: round(x), y: round(y), width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        Self.logger.notice("showListening source=\(anchorSource, privacy: .public) frame=\(Int(frame.origin.x)),\(Int(frame.origin.y)) \(Int(frame.width))x\(Int(frame.height))")
    }

    func update(tokens: [LiveTranscriptToken], finalizing: Bool = false) {
        guard !tokens.isEmpty else { return }
        viewModel.tokens = Self.tailTrimmed(tokens, maxChars: 210)
        viewModel.isFinalizing = finalizing
        viewModel.isVisible = true
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide(reason: String) {
        guard viewModel.isVisible || panel.isVisible else { return }
        Self.logger.notice("hide reason=\(reason, privacy: .public)")
        viewModel.isVisible = false
        viewModel.isFinalizing = false
        viewModel.tokens = []
        panel.orderOut(nil)
    }

    /// Keeps the preview bubble compact (trailing ~3 lines) during long dictations
    /// while preserving full text for final delivery.
    private static func tailTrimmed(_ tokens: [LiveTranscriptToken], maxChars: Int) -> [LiveTranscriptToken] {
        let total = tokens.reduce(0) { $0 + $1.text.count + 1 }
        guard total > maxChars else { return tokens }

        var kept: [LiveTranscriptToken] = []
        var budget = maxChars
        for token in tokens.reversed() {
            if token.text.count <= budget {
                kept.append(token)
                budget -= (token.text.count + 1)
            } else if budget > 12 {
                let words = token.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                var tailWords: [String] = []
                var used = 0
                for w in words.reversed() {
                    if used + w.count + 1 > budget { break }
                    tailWords.append(w)
                    used += w.count + 1
                }
                if !tailWords.isEmpty {
                    let text = "… " + tailWords.reversed().joined(separator: " ")
                    kept.append(LiveTranscriptToken(text, style: token.style))
                }
                break
            } else {
                break
            }
        }
        return kept.reversed()
    }
}

private struct LivePreviewBubble: View {
    @ObservedObject var model: LivePreviewController.ViewModel

    var body: some View {
        ZStack(alignment: model.alignBottom ? .bottom : .top) {
            Color.clear
            if model.isVisible {
                bubbleContent
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .frame(
            width: LivePreviewController.canvasSize.width,
            height: LivePreviewController.canvasSize.height,
            alignment: model.alignBottom ? .bottom : .top
        )
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var bubbleContent: some View {
        if model.tokens.isEmpty {
            HStack(spacing: 6) {
                PulsingAmberDot()
                Text("Listening…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(bubbleBackground)
            .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 3)
        } else {
            Text(attributedTranscript)
                .font(.system(size: 13.5, weight: .regular))
                .lineSpacing(3)
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420, alignment: .leading)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(bubbleBackground)
                .shadow(color: .black.opacity(0.50), radius: 12, x: 0, y: 4)
        }
    }

    private var bubbleBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Palette.surface.opacity(0.96))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Palette.border, lineWidth: 1)
            )
    }

    private var attributedTranscript: AttributedString {
        var out = AttributedString()
        for (index, token) in model.tokens.enumerated() {
            if index > 0 {
                out.append(AttributedString(" "))
            }
            var piece = AttributedString(token.text)
            switch token.style {
            case .settled:
                piece.foregroundColor = Palette.textSecondary
            case .fresh:
                piece.foregroundColor = Palette.amberBright
                piece.font = .system(size: 13.5, weight: .medium)
            case .struck:
                piece.foregroundColor = Palette.textSecondary.opacity(0.48)
                piece.strikethroughStyle = .single
                piece.strikethroughColor = NSColor(Palette.amber.opacity(0.65))
            }
            out.append(piece)
        }
        if !model.isFinalizing {
            var caret = AttributedString(" |")
            caret.foregroundColor = Palette.amber
            caret.font = .system(size: 13.5, weight: .semibold)
            out.append(caret)
        }
        return out
    }
}

private struct PulsingAmberDot: View {
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(Palette.amber.opacity(dim ? 0.35 : 1.0))
            .frame(width: 5, height: 5)
            .onAppear {
                guard !Motion.reduce else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    dim = true
                }
            }
    }
}
