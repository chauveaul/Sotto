import AppKit
import ApplicationServices
import SottoCore

struct FocusedTextSnapshot {
    let appBundleId: String?
    let appName: String?
    let isPasswordField: Bool
    let textBeforeCursor: String
    let selectedText: String
    /// Text caret bounds in AppKit screen coordinates (bottom-left origin), when exposed by AX.
    let caretScreenRect: CGRect?
}

/// Inspects the frontmost application and focused Accessibility element so Sotto
/// can apply per-app tone rules, password-field protection, mid-sentence spacing/
/// capitalization, and Select-to-Rewrite.
@MainActor
enum AccessibilityContext {
    static func capture() -> FocusedTextSnapshot {
        let app = NSWorkspace.shared.frontmostApplication
        let bundleId = app?.bundleIdentifier
        let appName = app?.localizedName

        guard Permissions.accessibilityTrusted else {
            return FocusedTextSnapshot(
                appBundleId: bundleId,
                appName: appName,
                isPasswordField: false,
                textBeforeCursor: "",
                selectedText: "",
                caretScreenRect: nil
            )
        }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
            let focusedRef
        else {
            return FocusedTextSnapshot(
                appBundleId: bundleId,
                appName: appName,
                isPasswordField: false,
                textBeforeCursor: "",
                selectedText: "",
                caretScreenRect: nil
            )
        }

        let element = focusedRef as! AXUIElement
        let role = copyString(element, attribute: kAXRoleAttribute) ?? ""
        let subrole = copyString(element, attribute: kAXSubroleAttribute) ?? ""
        let isPassword = subrole == "AXSecureTextField" || role == "AXSecureTextField"
        let caretRect = extractCaretScreenRect(from: element)

        // Never read text from password fields.
        if isPassword {
            return FocusedTextSnapshot(
                appBundleId: bundleId,
                appName: appName,
                isPasswordField: true,
                textBeforeCursor: "",
                selectedText: "",
                caretScreenRect: caretRect
            )
        }

        let selectedText = copyString(element, attribute: kAXSelectedTextAttribute) ?? ""
        let beforeCursor = extractTextBeforeCursor(from: element)

        return FocusedTextSnapshot(
            appBundleId: bundleId,
            appName: appName,
            isPasswordField: false,
            textBeforeCursor: beforeCursor,
            selectedText: selectedText,
            caretScreenRect: caretRect
        )
    }

    private static func extractCaretScreenRect(from element: AXUIElement) -> CGRect? {
        // Primary display height for Quartz (top-left) -> AppKit (bottom-left) conversion.
        guard let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first else {
            return nil
        }
        let primaryHeight = primaryScreen.frame.height

        func toAppKit(_ quartz: CGRect, maxHeight: CGFloat, maxWidth: CGFloat) -> CGRect? {
            guard quartz.origin.x.isFinite, quartz.origin.y.isFinite,
                quartz.size.width.isFinite, quartz.size.height.isFinite,
                quartz.size.height >= 6, quartz.size.height <= maxHeight,
                quartz.size.width <= maxWidth
            else { return nil }
            // Reject uninitialized (0, 0) rects returned by apps that don't implement AXBoundsForRange.
            guard quartz.origin.x > 1 || quartz.origin.y > 1 else { return nil }
            let converted = CGRect(
                x: quartz.origin.x,
                y: primaryHeight - quartz.origin.y - quartz.size.height,
                width: max(quartz.size.width, 2),
                height: quartz.size.height
            )
            guard NSScreen.screens.contains(where: { $0.frame.intersects(converted.insetBy(dx: -4, dy: -4)) }) else {
                return nil
            }
            return converted
        }

        // 1. Exact caret bounds via AXBoundsForRange.
        if let sel = copySelectedRange(element) {
            let candidates: [CFRange] = [
                CFRange(location: sel.location, length: 0),
                CFRange(location: max(0, sel.location - 1), length: 1),
            ]
            for var range in candidates {
                guard let rangeVal = AXValueCreate(.cfRange, &range) else { continue }
                var boundsRef: CFTypeRef?
                let err = AXUIElementCopyParameterizedAttributeValue(
                    element,
                    kAXBoundsForRangeParameterizedAttribute as CFString,
                    rangeVal,
                    &boundsRef
                )
                if err == .success, let boundsRef {
                    let axVal = boundsRef as! AXValue
                    var rect = CGRect.zero
                    if AXValueGetType(axVal) == .cgRect, AXValueGetValue(axVal, .cgRect, &rect),
                        let appKitRect = toAppKit(rect, maxHeight: 90, maxWidth: 400)
                    {
                        return appKitRect
                    }
                }
            }
        }

        // 2. Fallback: compact single-line text field frame (e.g. search bar / input box).
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
            let posRef, let sizeRef
        {
            var pt = CGPoint.zero
            var sz = CGSize.zero
            if AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
                AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz),
                sz.height > 8, sz.height <= 56
            {
                return toAppKit(CGRect(origin: pt, size: sz), maxHeight: 56, maxWidth: 900)
            }
        }

        return nil
    }

    private static func extractTextBeforeCursor(from element: AXUIElement) -> String {
        guard let range = copySelectedRange(element) else { return "" }
        let cursor = range.location
        guard cursor > 0 else { return "" }

        let lookback = min(cursor, 120)
        var cfRange = CFRange(location: cursor - lookback, length: lookback)

        // Prefer parameterized string-for-range (works efficiently on large docs / web views).
        if let rangeVal = AXValueCreate(.cfRange, &cfRange) {
            var sliceRef: CFTypeRef?
            let err = AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                rangeVal,
                &sliceRef
            )
            if err == .success, let slice = sliceRef as? String {
                return slice
            }
        }

        // Fallback: slice AXValue directly.
        if let full = copyString(element, attribute: kAXValueAttribute) {
            let ns = full as NSString
            let safeStart = max(0, min(cursor - lookback, ns.length))
            let safeLen = max(0, min(lookback, ns.length - safeStart))
            if safeLen > 0 {
                return ns.substring(with: NSRange(location: safeStart, length: safeLen))
            }
        }
        return ""
    }

    private static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func copySelectedRange(_ element: AXUIElement) -> CFRange? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
            let ref
        else { return nil }
        let axVal = ref as! AXValue
        guard AXValueGetType(axVal) == .cfRange else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axVal, .cfRange, &range) else { return nil }
        return range
    }
}
