import CSottoUI
import Foundation
import SottoCore

/// What the pill shows, and what its buttons do.
@MainActor
protocol PillModel: AnyObject {
    var state: DictationState { get }
    var levels: [Float] { get }
    var isMicSilent: Bool { get }
    var isRewriteMode: Bool { get }
    var canUndo: Bool { get }
    var isEngineReady: Bool { get }
    var engineError: String? { get }
    var needsAttention: Bool { get }
    var hotKeyLabel: String { get }
    func toggle()
    func finish()
    func undoLast()
    func openSettings()
    func transcribe(_ url: URL)
}

/// The slim pill in the middle of the right screen edge. Same shapes, sizes and
/// timings as on macOS.
@MainActor
final class Pill {
    static let canvas = (width: 290.0, height: 240.0)

    private unowned let model: PillModel
    private var overlay: OpaquePointer!
    private(set) var hovered = false
    private var collapse: DispatchWorkItem?
    private var breathing: DispatchSourceTimer?
    private var started = Date()

    // Animated shape: a spring per value, like SwiftUI's on macOS.
    private struct Spring {
        var value: Double
        var velocity = 0.0
        /// Returns true once it has settled.
        mutating func step(to target: Double, _ seconds: Double) -> Bool {
            let omega = 2 * Double.pi / 0.30, damping = 0.84
            for _ in 0..<4 {
                let dt = seconds / 4
                velocity += (omega * omega * (target - value) - 2 * damping * omega * velocity) * dt
                value += velocity * dt
            }
            guard abs(target - value) < 0.1, abs(velocity) < 1 else { return false }
            value = target
            velocity = 0
            return true
        }
    }
    private var width = Spring(value: 20)
    private var height = Spring(value: 58)
    private var radius = Spring(value: 10)
    /// 0 to 1 while new content fades in.
    private var fade = 1.0
    private var shownContent = ""

    init(model: PillModel) {
        self.model = model
        var events = ui_overlay_events()
        events.context = Unmanaged.passUnretained(self).toOpaque()
        events.draw = { context, cr, _, _ in onMain(context, Pill.self) { $0.draw(cr!) } }
        events.pointer = { context, kind, x, y in onMain(context, Pill.self) { $0.pointer(kind, x, y) } }
        events.dropped = { context, path in
            let path = String(cString: path!)
            onMain(context, Pill.self) { $0.model.transcribe(URL(fileURLWithPath: path)) }
        }
        events.tick = { context, seconds in onMain(context, Pill.self) { $0.tick(seconds) } }
        overlay = ui_overlay_new("sotto", Int32(Self.canvas.width), Int32(Self.canvas.height), 0, &events)
        updateRegion()
    }

    private var isShown = false

    /// Opens the pill, or moves it to the screen in use.
    func show(onFocusedOutput: Bool) {
        isShown = true
        ui_overlay_show(overlay, onFocusedOutput)
    }
    func showIfNeeded(onFocusedOutput: Bool) {
        if !isShown { show(onFocusedOutput: onFocusedOutput) }
    }
    func hide() {
        guard isShown else { return }
        isShown = false
        setHovered(false)
        ui_overlay_hide(overlay)
    }

    /// Call when a recording starts: the drawer gives way to the waveform.
    func willRecord() {
        collapse?.cancel()
        collapse = nil
        hovered = false
    }

    // MARK: Shape

    private var targetSize: (width: Double, height: Double) {
        switch model.state {
        case .idle: return hovered ? (56, 96) : (20, 58)
        case .recording: return (34, model.isMicSilent ? 174 : 152)
        case .transcribing: return (28, 74)
        case .done(let message):
            // Longer messages than on macOS exist here, so the pill grows to fit them.
            let text = draw_text_size(escapeMarkup(message), 11.5, 500, 0, 1, 0).width
            let needed = 11 + 13 + text + 11 + (model.canUndo ? undoWidth + 9 : 0)
            return (min(max(model.canUndo ? 158 : 114, needed), 278), 36)
        case .failed(let message):
            let size = draw_text_size(escapeMarkup(message), 11.5, 500, 179, 3, 0)
            return (224, max(48, size.height + 18))
        }
    }

    private var undoWidth: Double { draw_text_size("Undo", 10.5, 500, 0, 1, 0).width }

    private var targetRadius: Double {
        switch model.state {
        case .idle: return hovered ? 15 : 10
        case .recording: return 14
        case .transcribing, .done: return 12
        case .failed: return 15
        }
    }

    /// Names what is shown inside, to fade when it changes.
    private var contentName: String {
        switch model.state {
        case .idle: return hovered ? "drawer" : "handle"
        case .recording: return "recording"
        case .transcribing: return "transcribing"
        case .done(let message): return "done \(message)"
        case .failed(let message): return "failed \(message)"
        }
    }

    /// The window lets every click through except on this shape.
    private func updateRegion() {
        let size = targetSize
        ui_overlay_set_region(
            overlay, Self.canvas.width - size.width, (Self.canvas.height - size.height) / 2, size.width, size.height)
    }

    /// Call after anything in the model changed.
    func refresh(animated: Bool) {
        guard animated else {
            ui_overlay_redraw(overlay)
            return
        }
        if case .idle = model.state {} else { hovered = false }
        if hintAction == .finish, contentName != "recording" { updateHint(nil) }
        if contentName != shownContent {
            shownContent = contentName
            fade = 0
        }
        updateRegion()
        updateBreathing()
        ui_overlay_animate(overlay)
        ui_overlay_redraw(overlay)
    }

    private func tick(_ seconds: Double) -> Bool {
        let size = targetSize
        guard ui_animations_enabled() else {
            // Reduced motion: no movement, only a short fade.
            width = Spring(value: size.width)
            height = Spring(value: size.height)
            radius = Spring(value: targetRadius)
            fade = min(1, fade + seconds / 0.16)
            return fade < 1
        }
        fade = min(1, fade + seconds / 0.18)
        let settled = [
            width.step(to: size.width, seconds), height.step(to: size.height, seconds),
            radius.step(to: targetRadius, seconds),
        ]
        return settled.contains(false) || fade < 1
    }

    /// The bars breathe while transcribing. A slow timer rather than every frame,
    /// so the processor is left to the speech model.
    private func updateBreathing() {
        var active = false
        if case .transcribing = model.state { active = ui_animations_enabled() }
        guard active != (breathing != nil) else { return }
        breathing?.cancel()
        breathing = nil
        guard active else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 0.09)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                ui_overlay_redraw(self.overlay)
            }
        }
        timer.resume()
        breathing = timer
    }

    // MARK: Pointer

    private func setHovered(_ value: Bool) {
        collapse?.cancel()
        collapse = nil
        guard hovered != value else { return }
        hovered = value
        refresh(animated: true)
    }

    private func pointer(_ kind: ui_pointer, _ x: Double, _ y: Double) {
        switch kind {
        case UI_ENTER:
            if case .idle = model.state { setHovered(true) }
            updateHint(action(at: x, y))
        case UI_LEAVE:
            updateHint(nil)
            guard hovered, collapse == nil else { return }
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.setHovered(false) } }
            collapse = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        default:
            defer { updateHint(nil) }
            switch action(at: x, y) {
            case .dictate: model.toggle()
            case .settings: model.openSettings()
            case .finish: model.finish()
            case .undo: model.undoLast()
            case nil: break
            }
        }
    }

    private enum Action { case dictate, settings, finish, undo }

    private func action(at x: Double, _ y: Double) -> Action? {
        let middle = Self.canvas.height / 2
        switch model.state {
        case .idle where hovered: return y < middle + 12 ? .dictate : .settings
        case .recording: return .finish
        case .done where model.canUndo: return x > Self.canvas.width - undoWidth - 20 ? .undo : nil
        default: return nil
        }
    }

    // MARK: Hints

    /// Like a tooltip, but drawn beside the pill: GTK's would cover the buttons.
    private var hint: String?
    private var hintAction: Action?
    private var hintWork: DispatchWorkItem?

    private func updateHint(_ action: Action?) {
        guard action != hintAction else { return }
        hintAction = action
        hintWork?.cancel()
        hintWork = nil
        if hint != nil {
            hint = nil
            ui_overlay_redraw(overlay)
        }
        let text: String
        switch action {
        case .dictate: text = model.hotKeyLabel == "Off" ? "Dictate" : "Dictate (\(model.hotKeyLabel))"
        case .settings: text = "Settings"
        case .finish: text = "Click to stop & insert · Esc to cancel"
        case .undo, nil: return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hintAction == action else { return }
                self.hint = text
                ui_overlay_redraw(self.overlay)
            }
        }
        hintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func drawHint(_ cr: OpaquePointer, _ text: String, right: Double) {
        let markup = escapeMarkup(text)
        let size = draw_text_size(markup, 10.5, 500, 0, 1, 0)
        let width = size.width + 16, height = size.height + 9
        let x = right - 8 - width
        var y = Self.canvas.height / 2 - height / 2
        if hintAction == .dictate { y -= 17 } else if hintAction == .settings { y += 26 }
        draw_round_rect(cr, x, y, width, height, 6)
        draw_shadow(cr, Palette.black.opacity(0.30), 4, 0, 1)
        draw_fill(cr, Palette.surface)
        draw_round_rect(cr, x + 0.5, y + 0.5, width - 1, height - 1, 5.5)
        draw_stroke(cr, Palette.border, 1)
        draw_text(cr, markup, x + 8, y + 4.5, 10.5, 500, 0, 1, 0, Palette.textPrimary)
    }

    // MARK: Drawing

    func draw(_ cr: OpaquePointer) {
        let w = width.value, h = height.value
        let x = Self.canvas.width - w, y = (Self.canvas.height - h) / 2
        let recording: Bool = { if case .recording = model.state { return true } else { return false } }()
        let open: Bool = { if case .idle = model.state { return hovered } else { return true } }()

        draw_flush_right(cr, x, y, w, h, radius.value, false)
        draw_shadow(
            cr, recording ? Palette.amber.opacity(0.18) : Palette.black.opacity(0.35), open ? 12 : 5, -3, 1)
        draw_fill(cr, Palette.surface)
        draw_flush_right(cr, x + 0.5, y + 0.5, w - 0.5, h - 1, radius.value, true)
        let energy = model.levels.isEmpty ? 0 : Double(model.levels.reduce(0, +)) / Double(model.levels.count)
        draw_stroke(
            cr, recording ? Palette.amberBorder.opacity(0.65 + 0.35 * min(max(energy, 0), 1)) : Palette.border, 1)

        draw_save(cr)
        draw_flush_right(cr, x, y, w, h, radius.value, false)
        draw_clip(cr)
        if fade < 1 { draw_push(cr) }
        drawContent(cr, center: x + w / 2, middle: Self.canvas.height / 2, left: x, width: w)
        if fade < 1 { draw_pop(cr, fade) }
        draw_restore(cr)
        if let hint { drawHint(cr, hint, right: x) }
    }

    private func drawContent(_ cr: OpaquePointer, center: Double, middle: Double, left: Double, width: Double) {
        switch model.state {
        case .idle:
            if hovered { drawDrawer(cr, center, middle) } else { drawHandle(cr, center + 0.5, middle) }
        case .recording: drawWaveform(cr, center, middle)
        case .transcribing: drawBreathing(cr, center, middle)
        case .done(let message):
            // The final width, so nothing is shortened while the pill is still growing.
            let room = targetSize.width - 35 - (model.canUndo ? undoWidth + 9 : 0)
            let text = draw_text_size(escapeMarkup(message), 11.5, 500, 0, 1, 0).width
            // Centered, unless Undo sits at the other end.
            let start = left + 11 + (model.canUndo ? 0 : max(0, (width - 22 - 13 - text) / 2))
            draw_circle(cr, start + 3, middle, 3)
            draw_fill(cr, Palette.emerald)
            drawLine(message, cr, start + 13, middle, 11.5, Palette.textPrimary, width: ceil(room))
            if model.canUndo {
                drawLine("Undo", cr, left + width - 11 - undoWidth, middle, 10.5, Palette.textSecondary)
            }
        case .failed(let message):
            Icon.warning.draw(cr, x: left + 17, y: middle, size: 13, color: Palette.amber)
            let markup = escapeMarkup(message)
            let size = draw_text_size(markup, 11.5, 500, 179, 3, 0)
            draw_text(cr, markup, left + 31, middle - size.height / 2, 11.5, 500, 179, 3, 0, Palette.textPrimary)
        }
    }

    private func drawLine(
        _ text: String, _ cr: OpaquePointer, _ x: Double, _ middle: Double, _ size: Double, _ color: ui_color,
        width: Double = 0
    ) {
        let markup = escapeMarkup(text)
        let height = draw_text_size(markup, size, 500, 0, 1, 0).height
        draw_text(cr, markup, x, middle - height / 2, size, 500, width, 1, 0, color)
    }

    private func bar(_ cr: OpaquePointer, _ center: Double, _ y: Double, _ width: Double, _ height: Double) {
        draw_round_rect(cr, center - width / 2, y - height / 2, width, height, height / 2)
    }

    private func drawHandle(_ cr: OpaquePointer, _ center: Double, _ middle: Double) {
        let color: ui_color =
            model.engineError != nil
            ? Palette.orange
            : model.isEngineReady ? Palette.amber.opacity(0.88) : Palette.textSecondary.opacity(0.6)
        for (i, width) in [4.0, 7, 10, 7, 4].enumerated() {
            bar(cr, center, middle + Double(i - 2) * 5.7, width, 2.2)
            draw_shadow(cr, Palette.amber.opacity(0.35), 3, 0, 0)
            draw_fill(cr, color)
        }
    }

    private func drawDrawer(_ cr: OpaquePointer, _ center: Double, _ middle: Double) {
        let y = middle - 17
        draw_circle(cr, center, y, 21)
        draw_fill(cr, Palette.amber.opacity(0.14))
        draw_circle(cr, center, y, 20.5)
        draw_stroke(cr, Palette.amber.opacity(0.32), 1)
        draw_circle(cr, center, y, 17)
        draw_shadow(cr, Palette.amber.opacity(0.35), 6, 0, 0)
        draw_fill_gradient(cr, center, y - 17, center, y + 17, [Palette.amberBright, Palette.amber, Palette.amberDeep], 3)
        Icon.microphone.draw(cr, x: center, y: y, size: 16.5, color: Palette.surface)
        Icon.gear.draw(cr, x: center, y: middle + 26, size: 15, color: Palette.textSecondary)
        if model.needsAttention {
            draw_circle(cr, center + 9, middle + 19, 2.5)
            draw_fill(cr, Palette.amber)
        }
    }

    private func drawWaveform(_ cr: OpaquePointer, _ center: Double, _ middle: Double) {
        let half = model.levels.prefix(8).map(Double.init)
        let bars = half.reversed() + half
        let mid = Double(bars.count - 1) / 2
        // Bars plus the optional icons, stacked and centered as one block.
        let barsHeight = Double(bars.count) * 2.6 + Double(bars.count - 1) * 3.5
        let total = barsHeight + (model.isRewriteMode ? 16 : 0) + (model.isMicSilent ? 17 : 0)
        var y = middle - total / 2
        if model.isRewriteMode {
            Icon.sparkles.draw(cr, x: center, y: y + 5.5, size: 11, color: Palette.amberBright)
            y += 16
        }
        for (i, level) in bars.enumerated() {
            let distance = abs(Double(i) - mid) / max(mid, 1)
            let width = 4 + 19 * level * max(0.32, 1 - distance * 0.58)
            bar(cr, center, y + 1.3 + Double(i) * 6.1, width, 2.6)
            draw_fill_gradient(
                cr, center - width / 2, 0, center + width / 2, 0,
                [
                    Palette.amberBright.opacity(0.70 + 0.30 * (1 - distance)),
                    Palette.amber.opacity(0.55 + 0.45 * (1 - distance)),
                ], 2)
        }
        if model.isMicSilent {
            Icon.microphoneOff.draw(cr, x: center, y: y + barsHeight + 11, size: 13, color: Palette.amberBright)
        }
    }

    private func drawBreathing(_ cr: OpaquePointer, _ center: Double, _ middle: Double) {
        let t = Date().timeIntervalSince(started) * 4.5
        for i in 0..<7 {
            let phase = ui_animations_enabled() ? 0.5 + 0.5 * sin(t - Double(i) * 0.7) : 0.5
            bar(cr, center, middle + Double(i - 3) * 5.9, 4.5 + 10 * phase, 2.4)
            draw_fill(cr, Palette.amber.opacity(0.45 + 0.50 * phase))
        }
    }
}
