import AppKit
import SottoCore
import SwiftUI

/// Screen geometry for anchoring Sotto to the middle of the right edge of the screen.
struct DockGeometry: Equatable {
    var screenFrame: CGRect
    var visibleFrame: CGRect

    /// Vertical center of the usable screen area on the right edge.
    var anchorY: CGFloat { visibleFrame.midY }
    /// Flush right edge of the screen.
    var anchorRightX: CGFloat { screenFrame.maxX }

    static func current(placement: DisplayPlacement = .rightEdge) -> DockGeometry {
        let screens = NSScreen.screens
        let chosen: NSScreen?
        switch placement {
        case .rightEdge:
            chosen = NSScreen.main ?? screens.first
        case .activeScreen, .menuBarOnly:
            let mouse = NSEvent.mouseLocation
            chosen = screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? screens.first
        }

        guard let screen = chosen else {
            let fallback = CGRect(x: 0, y: 0, width: 1440, height: 900)
            return DockGeometry(screenFrame: fallback, visibleFrame: fallback)
        }
        return DockGeometry(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
    }
}

/// A borderless, transparent panel pinned flush to the middle of the right screen edge.
/// It never becomes key, so the app you are dictating into keeps keyboard focus
/// and receives the paste.
final class NotchPanel: NSPanel {
    static let size = CGSize(width: 290, height: 240)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Delivers the first click to SwiftUI even though Sotto is never the active
/// app, and lets clicks outside the visible shape fall through to what's below.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    /// The visible shape, in SwiftUI's top-left coordinates.
    var activeRect: () -> CGRect = { .zero }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let yTop = isFlipped ? local.y : (bounds.height - local.y)
        guard activeRect().contains(CGPoint(x: local.x, y: yTop)) else { return nil }
        return super.hitTest(point)
    }
}
