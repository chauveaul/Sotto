import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Puts dictated text into the frontmost app: copy it, post ⌘V, then put the
/// previous clipboard back. Needs Accessibility to post the keystroke; without
/// it the text is left on the clipboard for the user to paste.
@MainActor
enum TextInserter {
    enum Outcome { case pasted, copiedOnly }

    static func insert(_ text: String) -> Outcome {
        let pb = NSPasteboard.general
        let saved = snapshot(pb)
        pb.clearContents()
        pb.setString(text, forType: .string)
        let ourChange = pb.changeCount

        guard Permissions.accessibilityTrusted else { return .copiedOnly }

        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        // Give the target app time to read the pasteboard, then restore it
        // unless something else has been copied meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                guard pb.changeCount == ourChange else { return }
                restore(saved, to: pb)
            }
        }
        return .pasted
    }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private static func snapshot(_ pb: NSPasteboard) -> Snapshot {
        (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    private static func restore(_ saved: Snapshot, to pb: NSPasteboard) {
        pb.clearContents()
        guard !saved.isEmpty else { return }
        let items = saved.map { pairs -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            return item
        }
        pb.writeObjects(items)
    }
}
