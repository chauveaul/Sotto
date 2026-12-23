import CSottoUI
import Foundation
import SottoEngine

#if canImport(Glibc)
    import Glibc
#endif

/// The focused window, with what Wayland itself doesn't tell: its process and
/// whether it runs under X11.
struct FocusedWindow: Equatable {
    var appID: String
    var title: String
    var pid: Int?
    var isX11 = false
}

/// niri's and Hyprland's own control sockets.
@MainActor
final class Compositor {
    enum Kind: Equatable {
        case niri(socket: String)
        case hyprland(directory: String)
        case other
    }

    let kind: Kind
    /// Esc was pressed while bound with `bindEscape`.
    var onEscape: (() -> Void)?
    /// Another screen got focus.
    var onFocusedOutputChanged: (() -> Void)?
    var onConfigReloaded: (() -> Void)?

    private var events: Int32 = -1
    private var watch: UInt32 = 0
    private var buffer = Data()
    private var focusedOutput: String?
    private var heartbeat: DispatchSourceTimer?
    /// Hyprland's address of the last window that had focus.
    private var lastWindow: String?

    init() {
        let env = ProcessInfo.processInfo.environment
        if let socket = env["NIRI_SOCKET"], !socket.isEmpty {
            kind = .niri(socket: socket)
        } else if let signature = env["HYPRLAND_INSTANCE_SIGNATURE"], let runtime = env["XDG_RUNTIME_DIR"] {
            kind = .hyprland(directory: "\(runtime)/hypr/\(signature)")
        } else {
            kind = .other
        }
    }

    var name: String {
        switch kind {
        case .niri: return "niri"
        case .hyprland: return "Hyprland"
        case .other: return ProcessInfo.processInfo.environment["XDG_CURRENT_DESKTOP"] ?? "unknown"
        }
    }

    // MARK: Focused window

    func focusedWindow() -> FocusedWindow? {
        switch kind {
        case .niri(let socket):
            guard let reply = Self.request("\"FocusedWindow\"\n", socket: socket, untilNewline: true),
                let window = Self.niriPayload(reply, "FocusedWindow") as? [String: Any]
            else { return nil }
            return FocusedWindow(
                appID: window["app_id"] as? String ?? "", title: window["title"] as? String ?? "",
                pid: window["pid"] as? Int)
        case .hyprland(let directory):
            guard let reply = Self.request("j/activewindow", socket: "\(directory)/.socket.sock"),
                let window = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
                let appID = window["class"] as? String
            else { return nil }
            return FocusedWindow(
                appID: appID, title: window["title"] as? String ?? "", pid: window["pid"] as? Int,
                isX11: window["xwayland"] as? Bool ?? false)
        case .other:
            return nil
        }
    }

    private static func niriPayload(_ reply: Data, _ name: String) -> Any? {
        let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
        return (object?["Ok"] as? [String: Any])?[name]
    }

    // MARK: Events

    func startEvents() {
        let path: String
        switch kind {
        case .niri(let socket): path = socket
        case .hyprland(let directory): path = "\(directory)/.socket2.sock"
        case .other: return
        }
        events = Self.connect(path)
        guard events >= 0 else { return }
        if case .niri = kind { _ = Self.send(events, "\"EventStream\"\n") }
        _ = fcntl(events, F_SETFL, O_NONBLOCK)
        watch = ui_watch_fd(
            events, { context in onMain(context, Compositor.self) { $0.readEvents() } },
            Unmanaged.passUnretained(self).toOpaque())
    }

    func stop() {
        unbindEscape()
        closeEvents()
    }

    private func closeEvents() {
        ui_unwatch(watch)
        watch = 0
        if events >= 0 { close(events) }
        events = -1
    }

    private func readEvents() {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(events, &bytes, bytes.count)
            if count > 0 {
                buffer.append(contentsOf: bytes[0..<count])
                continue
            }
            if count == 0 || (errno != EAGAIN && errno != EINTR) { closeEvents() }
            break
        }
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...end)
            handleEvent(line)
        }
    }

    private func handleEvent(_ line: String) {
        switch kind {
        case .hyprland:
            if line == "custom>>\(Self.escapeEvent)" { onEscape?() }
            if line.hasPrefix("configreloaded>>") { onConfigReloaded?() }
            if line.hasPrefix("activewindowv2>>") {
                let address = line.dropFirst(16)
                if !address.isEmpty, address.allSatisfy(\.isHexDigit) { lastWindow = String(address) }
            }
            if line.hasPrefix("focusedmon>>") {
                outputFocused(String(line.dropFirst(12).prefix { $0 != "," }))
            }
        case .niri(let socket):
            guard line.hasPrefix("{\"WorkspaceActivated\""), line.contains("\"focused\":true"),
                let reply = Self.request("\"FocusedOutput\"\n", socket: socket, untilNewline: true),
                let output = Self.niriPayload(reply, "FocusedOutput") as? [String: Any]
            else { return }
            outputFocused(output["name"] as? String)
        case .other: break
        }
    }

    private func outputFocused(_ name: String?) {
        guard let name, name != focusedOutput else { return }
        focusedOutput = name
        onFocusedOutputChanged?()
    }

    /// Call when monitors came or went: the focus may have moved without an event.
    func monitorsChanged() { focusedOutput = nil }

    /// Hyprland leaves nothing focused after a menu of the bar closes. This gives
    /// focus back to the window that had it, without moving the pointer.
    func restoreFocus() {
        guard case .hyprland(let directory) = kind, let lastWindow, focusedWindow() == nil else { return }
        _ = Self.request(
            """
            eval local warps = hl.get_config("cursor.no_warps") hl.config({ cursor = { no_warps = true } }) \
            hl.dispatch(hl.dsp.focus({ window = "address:0x\(lastWindow)" })) hl.config({ cursor = { no_warps = warps } })
            """, socket: "\(directory)/.socket.sock")
    }

    // MARK: Esc on Hyprland

    private static let escapeEvent = "sotto-cancel"

    /// Binds plain Esc until `unbindEscape`. The compositor drops the bind by itself
    /// if Sotto stops renewing it, so a crash can't leave Esc taken.
    func bindEscape() -> Bool {
        guard case .hyprland(let directory) = kind, events >= 0 else { return false }
        let socket = "\(directory)/.socket.sock"
        let bound = Self.request(
            """
            eval if sotto_escape then sotto_escape.bind:remove() sotto_escape.timer:set_enabled(false) end \
            local bind = hl.bind("Escape", hl.dsp.event("\(Self.escapeEvent)"), { description = "Cancel dictation", submap_universal = true }) \
            sotto_escape = { bind = bind, timer = hl.timer(function() bind:remove() sotto_escape = nil end, { timeout = 6000, type = "oneshot" }) }
            """, socket: socket)
        guard bound.map({ String(decoding: $0, as: UTF8.self) }) == "ok" else {
            Log("hotkeys").error("Hyprland refused to bind Esc")
            return false
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler {
            _ = Self.request("eval if sotto_escape then sotto_escape.timer:set_timeout(6000) end", socket: socket)
        }
        timer.resume()
        heartbeat = timer
        return true
    }

    func unbindEscape() {
        guard let heartbeat, case .hyprland(let directory) = kind else { return }
        heartbeat.cancel()
        self.heartbeat = nil
        _ = Self.request(
            "eval if sotto_escape then sotto_escape.bind:remove() sotto_escape.timer:set_enabled(false) sotto_escape = nil end",
            socket: "\(directory)/.socket.sock")
    }

    // MARK: Sockets

    private nonisolated static func connect(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard fd >= 0 else { return -1 }
        // A busy compositor must not hold up the start of a recording for long.
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return -1
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Glibc.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    private nonisolated static func send(_ fd: Int32, _ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return Glibc.send(fd, bytes, bytes.count, Int32(MSG_NOSIGNAL)) == bytes.count
    }

    private nonisolated static func request(_ text: String, socket path: String, untilNewline: Bool = false) -> Data? {
        let fd = connect(path)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard send(fd, text) else { return nil }
        var reply = Data()
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &bytes, bytes.count)
            guard count > 0 else { return reply.isEmpty ? nil : reply }
            reply.append(contentsOf: bytes[0..<count])
            if untilNewline, reply.last == 0x0A { return reply }
        }
    }
}
