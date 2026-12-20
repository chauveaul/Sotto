import AppKit
import SwiftUI

/// The notch silhouette: concave top corners that flow out of the menu bar and
/// rounded bottom corners, as in VibeNotch.
struct TopNotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in r: CGRect) -> Path {
        let t = min(topRadius, r.width / 4, r.height)
        let b = min(bottomRadius, (r.width - 2 * t) / 2, max(0, r.height - t))
        let k: CGFloat = 0.44771525
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addCurve(
            to: CGPoint(x: r.minX + t, y: r.minY + t),
            control1: CGPoint(x: r.minX + t * (1 - k), y: r.minY),
            control2: CGPoint(x: r.minX + t, y: r.minY + t * k))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addCurve(
            to: CGPoint(x: r.minX + t + b, y: r.maxY),
            control1: CGPoint(x: r.minX + t, y: r.maxY - b * k),
            control2: CGPoint(x: r.minX + t + b * k, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addCurve(
            to: CGPoint(x: r.maxX - t, y: r.maxY - b),
            control1: CGPoint(x: r.maxX - t - b * k, y: r.maxY),
            control2: CGPoint(x: r.maxX - t, y: r.maxY - b * k))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addCurve(
            to: CGPoint(x: r.maxX, y: r.minY),
            control1: CGPoint(x: r.maxX - t, y: r.minY + t * k),
            control2: CGPoint(x: r.maxX - t * (1 - k), y: r.minY))
        p.closeSubpath()
        return p
    }
}

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var standard: Animation {
        reduce ? .easeInOut(duration: 0.18) : .spring(response: 0.38, dampingFraction: 0.80)
    }
}

enum Palette {
    static let accent = Color(red: 0.24, green: 0.86, blue: 0.52)  // Sotto green (#3DDC84)
    static let recording = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let secondary = Color.white.opacity(0.6)
}

struct NotchRootView: View {
    @ObservedObject var model: DictationController

    var body: some View {
        let size = model.silhouetteSize
        let t = model.topRadius
        ZStack(alignment: .top) {
            TopNotchShape(topRadius: t, bottomRadius: model.bottomRadius)
                .fill(Color.black)
            VStack(spacing: 0) {
                restingStrip
                    .frame(height: model.geometry.notchHeight)
                if model.isOpen {
                    openContent
                        .padding(.horizontal, t + 14)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.standard, value: model.layoutKey)
        .environment(\.colorScheme, .dark)
    }

    /// The strip level with the notch: a status dot in the right "ear".
    private var restingStrip: some View {
        HStack {
            Spacer()
            Circle()
                .fill(model.dotColor)
                .frame(width: 6, height: 6)
                .shadow(color: model.dotColor.opacity(0.8), radius: 3)
                .padding(.trailing, model.geometry.hasPhysicalNotch ? model.topRadius + 10 : 0)
            if !model.geometry.hasPhysicalNotch { Spacer() }
        }
    }

    @ViewBuilder
    private var openContent: some View {
        switch model.state {
        case .idle:
            IdleMenu(model: model)
        case .recording(let started):
            RecordingRow(levels: model.levels, started: started, stop: model.finish, cancel: model.cancel)
        case .transcribing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Transcribing…").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            }
        case .done(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.accent)
                .lineLimit(2)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.orange)
                .lineLimit(2)
        }
    }
}

/// Shown when you hover the dot: start dictation, the hotkey, and any
/// permission that is still missing.
struct IdleMenu: View {
    @ObservedObject var model: DictationController

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button(action: model.toggle) {
                    Label("Dictate", systemImage: "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Palette.accent))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                Text(GlobalHotKey.defaultLabel)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.secondary)
                Spacer()
                Button(action: { NSApp.terminate(nil) }) {
                    Image(systemName: "power").foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                .help("Quit Sotto")
            }
            if !model.micGranted || !model.axTrusted || model.engineError != nil {
                HStack(spacing: 12) {
                    if !model.micGranted {
                        Button("Allow microphone", action: model.requestMicrophone)
                    }
                    if !model.axTrusted {
                        Button("Allow pasting", action: model.requestAccessibility)
                    }
                    if let err = model.engineError {
                        Text(err).foregroundStyle(.orange).lineLimit(1)
                    }
                    Spacer()
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(Palette.accent)
            }
        }
    }
}

/// The live waveform with a timer, a stop button and a cancel button.
struct RecordingRow: View {
    let levels: [Float]
    let started: Date
    let stop: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("Cancel")

            Waveform(levels: levels)
                .frame(maxWidth: .infinity)

            TimelineView(.periodic(from: started, by: 0.5)) { ctx in
                Text(Self.format(ctx.date.timeIntervalSince(started)))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.secondary)
            }

            Button(action: stop) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .frame(width: 9, height: 9)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Palette.recording))
            }
            .buttonStyle(.plain)
            .help("Stop and insert")
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Symmetric bars with the low speech bands in the middle.
struct Waveform: View {
    let levels: [Float]

    var body: some View {
        let half = Array(levels.prefix(8))
        let bars: [Float] = Array(half.reversed()) + half
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(Color.white.opacity(0.55 + 0.45 * Double(level)))
                    .frame(width: 3, height: 3 + 20 * CGFloat(level))
            }
        }
        .frame(height: 24)
        .animation(.easeOut(duration: 0.08), value: levels)
    }
}
