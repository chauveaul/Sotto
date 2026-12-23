import Foundation

#if canImport(OSLog)
    import OSLog
#endif

/// Diagnostics that never contain dictated text. Unified logging on macOS,
/// standard error (so the journal) on Linux.
public struct Log: Sendable {
    #if canImport(OSLog)
        private let logger: Logger
        public init(_ category: String) { logger = Logger(subsystem: "dev.chauveau.sotto", category: category) }
        public func notice(_ message: String) { logger.notice("\(message, privacy: .public)") }
        public func error(_ message: String) { logger.error("\(message, privacy: .public)") }
    #else
        private let category: String
        public init(_ category: String) { self.category = category }
        // <5> and <3> are the journal's notice and error levels.
        public func notice(_ message: String) { write("<5>", message) }
        public func error(_ message: String) { write("<3>", message) }
        /// Only with SOTTO_DEBUG set.
        public func debug(_ message: @autoclosure () -> String) {
            if Self.debugging { write("<7>", message()) }
        }
        private static let debugging = ProcessInfo.processInfo.environment["SOTTO_DEBUG"] != nil
        private func write(_ level: String, _ message: String) {
            let prefix = ProcessInfo.processInfo.environment["JOURNAL_STREAM"] == nil ? "" : level
            FileHandle.standardError.write(Data("\(prefix)sotto \(category): \(message)\n".utf8))
        }
    #endif
}
