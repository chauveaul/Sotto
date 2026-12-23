import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// Runs helper programs such as tar and FFmpeg.
///
/// Not with Foundation's `Process`: on Linux that opens an internet socket on
/// loopback to wait for the child, and Sotto runs with internet sockets blocked.
public struct Executable: Sendable {
    public enum Stream: Sendable { case output, errors }
    public struct LaunchError: LocalizedError {
        public let errorDescription: String?
    }

    public let path: String

    /// Finds a program the way a shell does. NixOS keeps none of them in fixed places.
    public init?(_ name: String) {
        if name.hasPrefix("/") {
            path = name
            return
        }
        let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":")
        guard let found = folders.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile) else {
            return nil
        }
        path = found
    }

    /// Waits for the program to end, and returns everything it wrote to `stream`.
    /// The other stream is discarded.
    public func run(_ arguments: [String], reading stream: Stream = .output) throws -> (status: Int32, data: Data) {
        // posix_spawn may report this only as exit code 127.
        guard access(path, X_OK) == 0 else { throw LaunchError(errorDescription: "\(path): \(String(cString: strerror(errno)))") }

        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw LaunchError(errorDescription: "Couldn't open a pipe") }
        // Another child started at the same time must not keep this pipe open.
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }

        #if canImport(Darwin)
            var actions: posix_spawn_file_actions_t?
        #else
            var actions = posix_spawn_file_actions_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        let (read, discarded) = stream == .output ? (STDOUT_FILENO, STDERR_FILENO) : (STDERR_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, discarded, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, ends[1], read)

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, path, &actions, nil, &argv, environ)
        close(ends[1])
        defer { close(ends[0]) }
        guard error == 0 else { throw LaunchError(errorDescription: String(cString: strerror(error))) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = Foundation.read(ends[0], &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer[0..<count]) } else if count == 0 || errno != EINTR { break }
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        // The exit code, or 128 + the signal, as a shell reports it.
        return (status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F), data)
    }
}
