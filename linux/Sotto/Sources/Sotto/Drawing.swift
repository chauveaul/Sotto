import CSottoUI
import Foundation

/// The same colors as the macOS app.
enum Palette {
    static let surface = hex(0x14161B)
    static let border = hex(0x2D313C)
    static let textPrimary = hex(0xF1F3F7)
    static let textSecondary = hex(0x8B92A2)
    static let amber = hex(0xF5A623)
    static let amberBright = hex(0xFCBF4B)
    static let amberDeep = hex(0xE68E15)
    static let amberBorder = hex(0x694B1B)
    static let emerald = hex(0x3DDC84)
    static let orange = hex(0xFF9F0A)
    static let gray = hex(0x8E8E93)
    static let red = hex(0xFF453A)
    static let white = hex(0xFFFFFF)
    static let black = hex(0x000000)

    private static func hex(_ v: UInt32) -> ui_color {
        ui_color(r: Double(v >> 16 & 255) / 255, g: Double(v >> 8 & 255) / 255, b: Double(v & 255) / 255, a: 1)
    }
}

extension ui_color {
    func opacity(_ value: Double) -> ui_color { ui_color(r: r, g: g, b: b, a: a * value) }
    var markup: String { String(format: "#%02x%02x%02x", Int(r * 255 + 0.5), Int(g * 255 + 0.5), Int(b * 255 + 0.5)) }
}

/// Drawn here because Apple's SF Symbols may not be used on other systems.
/// Each icon fills a square of `size` around (x, y).
enum Icon {
    case microphone, microphoneOff, gear, sparkles, warning

    func draw(_ cr: OpaquePointer, x: Double, y: Double, size: Double, color: ui_color) {
        draw_save(cr)
        draw_translate(cr, x, y)
        // Icons are designed on a 16-unit grid around the center.
        draw_scale(cr, size / 16, size / 16)
        switch self {
        case .microphone: Self.microphone(cr, color)
        case .microphoneOff:
            Self.microphone(cr, color)
            draw_move(cr, -6.5, -6.5)
            draw_line(cr, 6.5, 6.5)
            draw_stroke(cr, Palette.surface, 3.6)
            draw_move(cr, -6.5, -6.5)
            draw_line(cr, 6.5, 6.5)
            draw_stroke(cr, color, 1.5)
        case .gear:
            for i in 0..<8 {
                let angle = Double(i) * .pi / 4
                draw_move(cr, cos(angle) * 4, sin(angle) * 4)
                draw_line(cr, cos(angle) * 6.3, sin(angle) * 6.3)
                draw_stroke(cr, color, 2.6)
            }
            draw_circle(cr, 0, 0, 3.7)
            draw_stroke(cr, color, 3)
        case .sparkles:
            Self.star(cr, 1.5, 1, 6.2, color)
            Self.star(cr, -5, -4.6, 3, color)
        case .warning:
            draw_move(cr, 0, -5.8)
            draw_line(cr, 6.4, 5.2)
            draw_line(cr, -6.4, 5.2)
            draw_close(cr)
            draw_stroke(cr, color, 2)
            draw_move(cr, 0, -5.8)
            draw_line(cr, 6.4, 5.2)
            draw_line(cr, -6.4, 5.2)
            draw_close(cr)
            draw_fill(cr, color)
            draw_move(cr, 0, -1.8)
            draw_line(cr, 0, 1.4)
            draw_stroke(cr, Palette.surface, 1.6)
            draw_circle(cr, 0, 3.7, 0.95)
            draw_fill(cr, Palette.surface)
        }
        draw_restore(cr)
    }

    private static func microphone(_ cr: OpaquePointer, _ color: ui_color) {
        draw_round_rect(cr, -2.6, -7.4, 5.2, 9, 2.6)
        draw_fill(cr, color)
        draw_move(cr, 4.8, -1)
        draw_arc(cr, 0, -1, 4.8, 0, .pi)
        draw_stroke(cr, color, 1.5)
        draw_move(cr, 0, 4)
        draw_line(cr, 0, 6.6)
        draw_stroke(cr, color, 1.5)
        draw_move(cr, -2.6, 6.8)
        draw_line(cr, 2.6, 6.8)
        draw_stroke(cr, color, 1.5)
    }

    private static func star(_ cr: OpaquePointer, _ x: Double, _ y: Double, _ r: Double, _ color: ui_color) {
        let k = r * 0.16
        draw_move(cr, x, y - r)
        draw_curve(cr, x + k, y - k, x + k, y - k, x + r, y)
        draw_curve(cr, x + k, y + k, x + k, y + k, x, y + r)
        draw_curve(cr, x - k, y + k, x - k, y + k, x - r, y)
        draw_curve(cr, x - k, y - k, x - k, y - k, x, y - r)
        draw_fill(cr, color)
    }
}

func escapeMarkup(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}
