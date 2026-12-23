import Foundation

/// Runs `body` with the Swift object behind a C callback's context pointer.
/// Every such callback arrives on the main thread.
func onMain<T: AnyObject, R>(_ context: UnsafeMutableRawPointer?, _ type: T.Type, _ body: @MainActor (T) -> R) -> R {
    let object = Unmanaged<T>.fromOpaque(context!).takeUnretainedValue()
    return withoutActuallyEscaping(body) { body in
        MainActor.assumeIsolated { UncheckedBox(body(object)) }.value
    }
}

struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Keeps a Swift closure alive for as long as C holds on to it.
final class Closure<Argument> {
    let run: @MainActor (Argument) -> Void
    init(_ run: @escaping @MainActor (Argument) -> Void) { self.run = run }

    /// Retained: pass `releaseClosure` along with it.
    static func retained(_ run: @escaping @MainActor (Argument) -> Void) -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(Closure(run)).toOpaque()
    }
}

let releaseClosure: @convention(c) (UnsafeMutableRawPointer?) -> Void = { context in
    if let context { Unmanaged<AnyObject>.fromOpaque(context).release() }
}

extension Optional where Wrapped == UnsafePointer<CChar> {
    var string: String? { map { String(cString: $0) } }
}
