import CSottoUI
import CSottoWayland
import Foundation
import SottoCore

/// Words appearing while you speak. The compositor places the bubble at the text
/// cursor when the app has a text field Sotto can talk to; otherwise it opens
/// next to the pill.
@MainActor
final class Preview: PreviewDisplaying {
    private static let canvas = (width: 460.0, height: 180.0)
    private static let shadow = 12.0

    private let wayland: OpaquePointer?
    private var overlay: OpaquePointer!
    private var tokens: [LiveTranscriptToken] = []
    private var finalizing = false
    private var visible = false
    private var atCursor = false
    private var pulse: DispatchSourceTimer?
    private var pulseStart = Date()
    /// The bubble only grows during a recording, so it doesn't jitter.
    private var widest = 0.0

    init(wayland: OpaquePointer?) {
        self.wayland = wayland
        var events = ui_overlay_events()
        events.context = Unmanaged.passUnretained(self).toOpaque()
        events.draw = { context, cr, width, height in
            onMain(context, Preview.self) { preview in
                guard preview.visible else { return }
                let size = preview.bubbleSize
                draw_translate(cr, width - size.width, (height - size.height) / 2)
                preview.drawBubble(cr!)
            }
        }
        // Left of the pill at its widest while recording.
        overlay = ui_overlay_new("sotto-preview", Int32(Self.canvas.width), Int32(Self.canvas.height), 36, &events)
        ui_overlay_set_region(overlay, 0, 0, 0, 0)
    }

    func showListening(caretRect: CGRect?) {
        tokens = []
        finalizing = false
        visible = true
        widest = 0
        atCursor = wayland.map { sotto_im_get_status($0) == SOTTO_IM_ACTIVE } ?? false
        if !atCursor { ui_overlay_show(overlay, true) }
        pulseStart = Date()
        if ui_animations_enabled() {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
            timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.redraw() } }
            timer.resume()
            pulse = timer
        }
        redraw()
    }

    func update(tokens: [LiveTranscriptToken], finalizing: Bool) {
        guard visible, !tokens.isEmpty else { return }
        pulse?.cancel()
        pulse = nil
        self.tokens = LiveTranscriptDiffer.tail(of: tokens, maxCharacters: 210)
        self.finalizing = finalizing
        redraw()
    }

    func hide(reason: String) {
        pulse?.cancel()
        pulse = nil
        guard visible else { return }
        visible = false
        tokens = []
        if atCursor, let wayland { sotto_popup_hide(wayland) } else { ui_overlay_hide(overlay) }
    }

    private func redraw() {
        guard visible else { return }
        guard atCursor, let wayland else {
            ui_overlay_redraw(overlay)
            return
        }
        let size = bubbleSize, scale = ui_max_scale()
        let image = ui_image_new(Int32(size.width), Int32(size.height), scale)
        defer { ui_image_free(image) }
        drawBubble(ui_image_context(image)!)
        var width: Int32 = 0, height: Int32 = 0, stride: Int32 = 0
        let pixels = ui_image_pixels(image, &width, &height, &stride)
        if !sotto_popup_show(wayland, pixels, width, height, stride, scale) {
            atCursor = false
            ui_overlay_show(overlay, true)
            ui_overlay_redraw(overlay)
        }
    }

    // MARK: Drawing

    private var markup: String {
        var out = tokens.map { token -> String in
            let text = escapeMarkup(token.text)
            switch token.style {
            case .settled: return "<span color='\(Palette.textSecondary.markup)'>\(text)</span>"
            case .fresh: return "<span color='\(Palette.amberBright.markup)' weight='500'>\(text)</span>"
            case .struck:
                return "<span color='\(Palette.textSecondary.markup)' alpha='48%' strikethrough='true' strikethrough_color='\(Palette.amber.markup)'>\(text)</span>"
            }
        }.joined(separator: " ")
        if !finalizing { out += "<span color='\(Palette.amber.markup)' weight='600'> |</span>" }
        return out
    }

    private var textSize: ui_size { draw_text_size(markup, 13.5, 400, 420, 4, 3) }

    /// Whole pixels, shadow included.
    private var bubbleSize: (width: Double, height: Double) {
        let margin = 2 * Self.shadow
        guard !tokens.isEmpty else {
            let text = draw_text_size("Listening…", 11.5, 500, 0, 1, 0)
            return (ceil(text.width + 31 + margin), ceil(text.height + 12 + margin))
        }
        let text = textSize
        widest = max(widest, min(text.width, 420))
        return (ceil(widest + 26 + margin), ceil(text.height + 18 + margin))
    }

    private func drawBubble(_ cr: OpaquePointer) {
        let size = bubbleSize, s = Self.shadow
        draw_round_rect(cr, s, s, size.width - 2 * s, size.height - 2 * s, 12)
        // Smaller than on macOS: the compositor cuts the popup off at its margin.
        draw_shadow(cr, Palette.black.opacity(0.5), (s - 1) / 3, 0, 1)
        draw_fill(cr, Palette.surface.opacity(0.96))
        draw_round_rect(cr, s + 0.5, s + 0.5, size.width - 2 * s - 1, size.height - 2 * s - 1, 12)
        draw_stroke(cr, Palette.border, 1)
        if tokens.isEmpty {
            let phase = pulse == nil ? 1 : 0.675 + 0.325 * cos(Date().timeIntervalSince(pulseStart) * .pi / 0.7)
            draw_circle(cr, s + 12.5, size.height / 2, 2.5)
            draw_fill(cr, Palette.amber.opacity(phase))
            draw_text(cr, "Listening…", s + 21, s + 6, 11.5, 500, 0, 1, 0, Palette.textSecondary)
        } else {
            draw_text(cr, markup, s + 13, s + 9, 13.5, 400, 420, 4, 3, Palette.textPrimary)
        }
    }
}
