import Darwin
import Foundation

/// Dynamically loads `libsotto_llama.dylib` (compiled from `third_party/llama.cpp`)
/// so Smart LLM cleanup and Select-to-Rewrite work locally with Metal acceleration,
/// while degrading gracefully if the native dylib is absent.
final class LlamaBridge: @unchecked Sendable {
    static let shared = LlamaBridge()

    private typealias LoadFn = @convention(c) (UnsafePointer<CChar>?, Int32) -> Int32
    private typealias UnloadFn = @convention(c) () -> Void
    private typealias RewriteFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, Int32, Int64) -> UnsafeMutablePointer<CChar>?
    private typealias FreeFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var fnLoad: LoadFn?
    private var fnUnload: UnloadFn?
    private var fnRewrite: RewriteFn?
    private var fnFree: FreeFn?
    private var loadedModelPath: String?

    var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fnLoad != nil && fnRewrite != nil && fnFree != nil
    }

    private init() {
        loadLibrary()
    }

    private func loadLibrary() {
        let candidates = Self.libraryCandidates()
        for path in candidates {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let h = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { continue }
            guard let symLoad = dlsym(h, "sotto_llama_load_model"),
                let symUnload = dlsym(h, "sotto_llama_unload_model"),
                let symRewrite = dlsym(h, "sotto_llama_rewrite"),
                let symFree = dlsym(h, "sotto_llama_string_free")
            else {
                dlclose(h)
                continue
            }
            handle = h
            fnLoad = unsafeBitCast(symLoad, to: LoadFn.self)
            fnUnload = unsafeBitCast(symUnload, to: UnloadFn.self)
            fnRewrite = unsafeBitCast(symRewrite, to: RewriteFn.self)
            fnFree = unsafeBitCast(symFree, to: FreeFn.self)
            return
        }
    }

    private static func libraryCandidates() -> [String] {
        var paths: [String] = []
        if let env = ProcessInfo.processInfo.environment["SOTTO_LLAMA_LIB"] {
            paths.append(env)
        }
        if let fw = Bundle.main.privateFrameworksURL {
            paths.append(fw.appendingPathComponent("libsotto_llama.dylib").path)
        }
        if let exec = Bundle.main.executableURL {
            paths.append(
                exec.deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Frameworks/libsotto_llama.dylib").path
            )
        }
        #if DEBUG
            let packageDir = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            paths.append(packageDir.appendingPathComponent("Vendor/llama/lib/libsotto_llama.dylib").path)
        #endif
        return paths
    }

    func loadModel(path: String, threads: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let fnLoad else { return false }
        if loadedModelPath == path { return true }
        let ok = path.withCString { fnLoad($0, threads) } == 1
        if ok { loadedModelPath = path }
        return ok
    }

    func unloadModel() {
        lock.lock()
        defer { lock.unlock() }
        fnUnload?()
        loadedModelPath = nil
    }

    func rewrite(systemPrompt: String, userText: String, maxTokens: Int32, timeoutMs: Int64) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let fnRewrite, let fnFree else { return nil }
        let ptr: UnsafeMutablePointer<CChar>? = systemPrompt.withCString { sys in
            userText.withCString { usr in
                fnRewrite(sys, usr, maxTokens, timeoutMs)
            }
        }
        guard let ptr else { return nil }
        defer { fnFree(ptr) }
        return String(cString: ptr)
    }
}
