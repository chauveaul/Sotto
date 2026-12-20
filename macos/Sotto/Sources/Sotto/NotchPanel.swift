import AppKit
import SwiftUI

/// Where the notch is: the hardware notch on a notched built-in display, else
/// a menu-bar-high strip at the top centre of the main screen. Same approach
/// as VibeNotch's Geometry.swift.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var notch: CGRect
    var hasPhysicalNotch: Bool

    var notchWidth: CGFloat { notch.width }
    var notchHeight: CGFloat { notch.height }

    static func current() -> NotchGeometry {
        let screens = NSScreen.screens
        let notched = screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = notched ?? NSScreen.main ?? screens.first else {
            return NotchGeometry(screenFrame: .zero, notch: CGRect(x: 0, y: 0, width: 190, height: 24), hasPhysicalNotch: false)
        }
        let frame = screen.frame
        let insetTop = screen.safeAreaInsets.top
        if insetTop > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = frame.width - left.width - right.width
            let rect = CGRect(x: frame.minX + left.width, y: frame.maxY - insetTop, width: width, height: insetTop)
            return NotchGeometry(screenFrame: frame, notch: rect, hasPhysicalNotch: true)
        }
        let menuBar = max(24, frame.maxY - screen.visibleFrame.maxY)
        let width: CGFloat = 190
        let rect = CGRect(x: frame.midX - width / 2, y: frame.maxY - menuBar, width: width, height: menuBar)
        return NotchGeometry(screenFrame: frame, notch: rect, hasPhysicalNotch: false)
    }
}

/// A borderless, transparent panel pinned over the notch, above the menu bar.
/// It never becomes key, so the app you are dictating into keeps keyboard
/// focus and receives the paste.
final class NotchPanel: NSPanel {
    static let size = CGSize(width: 460, height: 150)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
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
