import AppKit
import SottoCore
import SwiftUI
import UniformTypeIdentifiers

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var standard: Animation {
        reduce ? .easeInOut(duration: 0.16) : .spring(response: 0.30, dampingFraction: 0.84)
    }
}

/// Visual tokens matching Sotto's obsidian & warm amber design system.
enum Palette {
    static let surface = Color(red: 0.078, green: 0.086, blue: 0.106)       // #14161B
    static let surfaceElevated = Color(red: 0.118, green: 0.129, blue: 0.157) // #1E2128
    static let border = Color(red: 0.176, green: 0.192, blue: 0.235)        // #2D313C
    static let textPrimary = Color(red: 0.945, green: 0.953, blue: 0.969)   // #F1F3F7
    static let textSecondary = Color(red: 0.545, green: 0.573, blue: 0.635) // #8B92A2

    static let amber = Color(red: 0.961, green: 0.651, blue: 0.137)         // #F5A623
    static let amberBright = Color(red: 0.988, green: 0.749, blue: 0.294)   // #FCBF4B
    static let amberDeep = Color(red: 0.902, green: 0.557, blue: 0.082)     // #E68E15
    static let amberFill = Color(red: 0.165, green: 0.125, blue: 0.067)     // #2A2011
    static let amberBorder = Color(red: 0.412, green: 0.294, blue: 0.106)   // #694B1B

    static let emerald = Color(red: 0.239, green: 0.863, blue: 0.518)       // #3DDC84
}

/// Right-edge flush shape: flat along the right screen edge, smoothly rounded on the left.
struct FlushRightShape: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let cr = min(radius, r.width, r.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
        p.addArc(
            center: CGPoint(x: r.minX + cr, y: r.minY + cr),
            radius: cr,
            startAngle: .degrees(270),
            endAngle: .degrees(180),
            clockwise: true
        )
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - cr))
        p.addArc(
            center: CGPoint(x: r.minX + cr, y: r.maxY - cr),
            radius: cr,
            startAngle: .degrees(180),
            endAngle: .degrees(90),
            clockwise: true
        )
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// 3-sided hairline stroke (top, left, bottom) leaving the right screen-edge seam completely clean.
struct FlushRightBorder: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let inset: CGFloat = 0.5
        let cr = min(radius, r.width - inset, (r.height - 2 * inset) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY + inset))
        p.addLine(to: CGPoint(x: r.minX + inset + cr, y: r.minY + inset))
        p.addArc(
            center: CGPoint(x: r.minX + inset + cr, y: r.minY + inset + cr),
            radius: cr,
            startAngle: .degrees(270),
            endAngle: .degrees(180),
            clockwise: true
        )
        p.addLine(to: CGPoint(x: r.minX + inset, y: r.maxY - inset - cr))
        p.addArc(
            center: CGPoint(x: r.minX + inset + cr, y: r.maxY - inset - cr),
            radius: cr,
            startAngle: .degrees(180),
            endAngle: .degrees(90),
            clockwise: true
        )
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - inset))
        return p
    }
}

struct NotchRootView: View {
    @ObservedObject var model: DictationController

    private var isRecording: Bool {
        if case .recording = model.state { return true }
        return false
    }

    private var cornerRadius: CGFloat {
        switch model.state {
        case .idle where !model.hovered: return 10
        case .recording: return 14
        case .transcribing: return 12
        case .done: return 12
        default: return 15
        }
    }

    private var strokeColor: Color {
        if isRecording {
            return Palette.amberBorder.opacity(0.65 + 0.35 * Double(model.audioEnergy))
        }
        return Palette.border
    }

    var body: some View {
        let size = model.silhouetteSize
        let cr = cornerRadius

        ZStack {
            FlushRightShape(radius: cr)
                .fill(Palette.surface)
                .overlay(
                    FlushRightBorder(radius: cr)
                        .stroke(strokeColor, lineWidth: 1)
                )
                .shadow(
                    color: (isRecording ? Palette.amber.opacity(0.18) : Color.black.opacity(0.35)),
                    radius: isRecording ? 12 : (model.isOpen ? 12 : 5),
                    x: -3,
                    y: 1
                )

            content
        }
        .frame(width: size.width, height: size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .animation(Motion.standard, value: model.layoutKey)
        .environment(\.colorScheme, .dark)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle where !model.hovered:
            restingHandle
        case .idle:
            IdleDrawerContent(model: model)
                .transition(.opacity)
        case .recording:
            VerticalRecordingStrip(
                levels: model.levels,
                isMicSilent: model.isMicSilent,
                isRewriteMode: model.isRewriteMode,
                stop: model.finish
            )
            .transition(.opacity)
        case .transcribing:
            VerticalTranscribingStrip()
                .transition(.opacity)
        case .done(let message):
            HStack(spacing: 7) {
                Circle()
                    .fill(Palette.emerald)
                    .frame(width: 6, height: 6)
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                if model.canUndo {
                    Spacer(minLength: 2)
                    Button("Undo", action: model.undoLast)
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(.horizontal, 11)
            .transition(.opacity)
        case .failed(let message):
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.amber)
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .transition(.opacity)
        }
    }

    /// Ultra-slim flush right-edge tab showing 5 subtle horizontal amber bars
    /// that expand into the live vertical waveform when dictating.
    private var restingHandle: some View {
        VStack(spacing: 3.5) {
            let widths: [CGFloat] = [4, 7, 10, 7, 4]
            ForEach(Array(widths.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(
                        model.engineError != nil
                            ? Color.orange
                            : (model.isEngineReady ? Palette.amber.opacity(0.88) : Palette.textSecondary.opacity(0.6))
                    )
                    .frame(width: w, height: 2.2)
            }
        }
        .shadow(color: Palette.amber.opacity(0.35), radius: 3)
        .padding(.leading, 1)
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                let url = URL(dataRepresentation: data, relativeTo: nil)
            else { return }
            Task { @MainActor in
                model.transcribeAudioFile(url: url)
            }
        }
        return true
    }
}

// MARK: - Vertical Recording Waveform Strip

/// Sleek flush right-edge vertical strip whose horizontal amber bars respond
/// live to incoming speech. Click anywhere on it (or press the hotkey) to stop
/// and insert; press Esc to cancel.
private struct VerticalRecordingStrip: View {
    let levels: [Float]
    let isMicSilent: Bool
    let isRewriteMode: Bool
    let stop: @MainActor () -> Void

    var body: some View {
        let half = Array(levels.prefix(8))
        let bars: [Float] = Array(half.reversed()) + half
        let center = Double(bars.count - 1) / 2.0

        Button(action: stop) {
            VStack(spacing: 5) {
                if isRewriteMode {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.amberBright)
                }

                VStack(alignment: .center, spacing: 3.5) {
                    ForEach(Array(bars.enumerated()), id: \.offset) { idx, level in
                        let dist = abs(Double(idx) - center) / max(center, 1)
                        let envelope = max(0.32, 1.0 - dist * 0.58)
                        let w = 4.0 + 19.0 * CGFloat(level) * CGFloat(envelope)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Palette.amberBright.opacity(0.70 + 0.30 * (1 - dist)),
                                        Palette.amber.opacity(0.55 + 0.45 * (1 - dist)),
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: w, height: 2.6)
                    }
                }
                .animation(.easeOut(duration: 0.07), value: levels)

                if isMicSilent {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.amberBright)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to stop & insert · Esc to cancel")
    }
}

/// Subtle breathing vertical amber bars while transcribing.
private struct VerticalTranscribingStrip: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.09)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate * 4.5
            VStack(spacing: 3.5) {
                ForEach(0..<7, id: \.self) { i in
                    let phase = Motion.reduce ? 0.5 : (0.5 + 0.5 * sin(t - Double(i) * 0.7))
                    let w = 4.5 + 10.0 * CGFloat(phase)
                    Capsule()
                        .fill(Palette.amber.opacity(0.45 + 0.50 * phase))
                        .frame(width: w, height: 2.4)
                }
            }
        }
    }
}

// MARK: - Idle Drawer (on hover only)

private struct IdleDrawerContent: View {
    @ObservedObject var model: DictationController

    var body: some View {
        VStack(spacing: 10) {
            Button(action: model.toggle) {
                ZStack {
                    Circle()
                        .fill(Palette.amber.opacity(0.14))
                        .overlay(Circle().stroke(Palette.amber.opacity(0.32), lineWidth: 1))
                        .frame(width: 42, height: 42)

                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Palette.amberBright, Palette.amber, Palette.amberDeep],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 34, height: 34)
                        .shadow(color: Palette.amber.opacity(0.35), radius: 6)

                    Image(systemName: "mic.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.surface)
                }
            }
            .buttonStyle(.plain)
            .help("Dictate (\(model.settings.hotKey.label))")

            Button(action: model.openSettings) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())

                    if model.needsStatusRow {
                        Circle()
                            .fill(Palette.amber)
                            .frame(width: 5, height: 5)
                            .offset(x: -4, y: 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
