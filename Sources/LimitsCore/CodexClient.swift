import Darwin
import Foundation

public protocol LimitsReading: Sendable {
    func read(executable: String?) async throws -> QuotaSnapshot
}

public struct CodexClient: LimitsReading {
    private let environment: [String: String]
    private let timeout: Duration

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, timeout: Duration = .seconds(20)) {
        self.environment = environment
        self.timeout = timeout
    }

    public func read(executable: String?) async throws -> QuotaSnapshot {
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let path = try resolve(executable)
            var childEnvironment = environment
            let directory = (path as NSString).deletingLastPathComponent
            let existing = environment["PATH", default: ""]
            childEnvironment["PATH"] = existing.isEmpty ? directory : "\(directory):\(existing)"
            let process = try ServerProcess(path: path, environment: childEnvironment)
            defer { process.stopAndWait() }
            try process.send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"mac_codex_limits","version":"0.1.0"}}}"#, deadline: deadline)
            _ = try WireProtocol.result(from: process.response(id: 1, deadline: deadline), isQuotaRequest: false)
            process.initialized = true
            try process.send(#"{"method":"initialized"}"#, deadline: deadline)
            try process.send(#"{"id":2,"method":"account/rateLimits/read"}"#, deadline: deadline)
            let response = try process.response(id: 2, deadline: deadline)
            let result = try WireProtocol.result(from: response, isQuotaRequest: true)
            return try WireProtocol.snapshot(from: result, receivedAt: Date())
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func resolve(_ configured: String?) throws -> String {
        func executable(_ path: String) -> Bool {
            var isDirectory: ObjCBool = false
            return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
        }
        if let configured {
            guard executable(configured) else { throw LimitsFailure.launch }
            return configured
        }
        for entry in environment["PATH", default: ""].split(separator: ":") {
            let path = (String(entry) as NSString).appendingPathComponent("codex")
            if executable(path) { return path }
        }
        throw LimitsFailure.launch
    }
}

// Owned by one worker. Spawn a group so the npm launcher and its native child
// are both stopped before the coordinator can start another attempt.
private final class ServerProcess {
    private let pid: pid_t
    private var input: Int32
    private let output: Int32
    private var errors: Int32
    private var buffer = Data()
    private var startupDiagnostic = Data()
    var initialized = false

    init(path: String, environment: [String: String]) throws {
        var all: [Int32] = []
        var transferred = false
        defer { if !transferred { all.forEach { _ = close($0) } } }
        func makePipe() throws -> (read: Int32, write: Int32) {
            var fds = [Int32](repeating: -1, count: 2)
            guard pipe(&fds) == 0 else { throw LimitsFailure.temporary }
            all.append(contentsOf: fds)
            for fd in fds {
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 else { throw LimitsFailure.temporary }
            }
            return (fds[0], fds[1])
        }
        let stdin = try makePipe(), stdout = try makePipe(), stderr = try makePipe()
        for fd in [stdin.write, stdout.read, stderr.read] {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw LimitsFailure.temporary }
        }
        guard fcntl(stdin.write, F_SETNOSIGPIPE, 1) != -1 else { throw LimitsFailure.temporary }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw LimitsFailure.temporary }
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (fd, target) in [(stdin.read, STDIN_FILENO), (stdout.write, STDOUT_FILENO), (stderr.write, STDERR_FILENO)] {
            guard posix_spawn_file_actions_adddup2(&actions, fd, target) == 0 else { throw LimitsFailure.temporary }
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw LimitsFailure.temporary }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            throw LimitsFailure.temporary
        }
        let argv = [strdup(path), strdup("app-server"), nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }), envp.dropLast().allSatisfy({ $0 != nil }) else {
            throw LimitsFailure.temporary
        }
        var child: pid_t = 0
        guard posix_spawn(&child, path, &actions, &attributes, argv, envp) == 0 else { throw LimitsFailure.launch }
        for fd in [stdin.read, stdout.write, stderr.write] { _ = close(fd) }
        pid = child
        input = stdin.write
        output = stdout.read
        errors = stderr.read
        transferred = true
    }

    private func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        if ContinuousClock.now >= deadline { throw LimitsFailure.temporary }
    }

    func send(_ line: String, deadline: ContinuousClock.Instant) throws {
        let bytes = Array((line + "\n").utf8)
        try bytes.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try check(deadline)
                let size = Darwin.write(input, bytes.baseAddress! + offset, bytes.count - offset)
                if size > 0 { offset += size }
                else if errno == EAGAIN || errno == EINTR {
                    var fd = pollfd(fd: input, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&fd, 1, 25)
                } else {
                    try drainErrors()
                    throw streamClosed()
                }
            }
        }
    }

    private func streamClosed() -> LimitsFailure {
        if !initialized {
            let diagnostic = String(decoding: startupDiagnostic, as: UTF8.self).lowercased()
            if diagnostic.contains("env: node:") || diagnostic.contains("bad cpu type") || diagnostic.contains("missing optional dependency") {
                return .launch
            }
            return .incompatible
        }
        return .temporary
    }

    private func drainErrors() throws {
        guard errors >= 0 else { return }
        var bytes = [UInt8](repeating: 0, count: 8192)
        let size = Darwin.read(errors, &bytes, bytes.count)
        if size > 0 && !initialized && startupDiagnostic.count < 8192 {
            startupDiagnostic.append(contentsOf: bytes.prefix(min(size, 8192 - startupDiagnostic.count)))
        } else if size == 0 {
            _ = close(errors)
            errors = -1
        } else if size < 0 && errno != EINTR && errno != EAGAIN {
            throw LimitsFailure.temporary
        }
    }

    func response(id: Int, deadline: ContinuousClock.Instant) throws -> [String: Any] {
        let maximumLineSize = 1_048_576
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            try check(deadline)
            while let newline = buffer.firstIndex(of: 10) {
                try check(deadline)
                let line = Data(buffer[..<newline])
                buffer.removeFirst(line.count + 1)
                if line.isEmpty { continue }
                guard line.count <= maximumLineSize else { throw LimitsFailure.incompatible }
                let message = try WireProtocol.object(from: line)
                if message["method"] != nil { continue }
                if WireProtocol.number(message["id"]) == Double(id) { return message }
            }
            guard buffer.count <= maximumLineSize else { throw LimitsFailure.incompatible }
            var fds = [pollfd(fd: output, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: errors, events: Int16(POLLIN), revents: 0)]
            let ready = poll(&fds, 2, 25)
            if ready < 0 && errno != EINTR { throw LimitsFailure.temporary }
            if ready <= 0 { continue }
            if fds[1].revents != 0 { try drainErrors() }
            if fds[0].revents != 0 {
                let size = Darwin.read(output, &bytes, bytes.count)
                if size > 0 { buffer.append(contentsOf: bytes.prefix(size)) }
                else if size == 0 { throw streamClosed() }
                else if errno != EINTR && errno != EAGAIN { throw LimitsFailure.temporary }
            }
        }
    }

    func stopAndWait() {
        _ = close(input)
        input = -1
        // Allow EOF to stop the server. Keep the leader unreaped until after
        // signaling the group, so its PID cannot be reused during teardown.
        _ = poll(nil, 0, 100)
        _ = kill(-pid, SIGTERM)
        _ = poll(nil, 0, 100)
        _ = kill(-pid, SIGKILL)
        while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
        _ = close(output)
        if errors >= 0 { _ = close(errors) }
    }
}
