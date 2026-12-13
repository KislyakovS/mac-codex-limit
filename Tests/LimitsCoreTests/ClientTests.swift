import Darwin
import Foundation
import Testing
@testable import LimitsCore

private struct FakeInstallation {
    let directory: URL
    var executable: String { directory.appendingPathComponent("codex").path }
    var pidFile: URL { directory.appendingPathComponent("pids") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("codex test \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func script(_ name: String = "codex", _ text: String) throws {
        let file = directory.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private let handshake = """
[ "$1" = app-server ] || exit 1
IFS= read -r line && case "$line" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
printf '%s\\n' '{"method":"ready"}' '{"id":9,"result":{}}' '{"id":1,"result":{}}'
IFS= read -r line && case "$line" in *'"method":"initialized"'*) ;; *) exit 1 ;; esac
IFS= read -r line && case "$line" in *'"method":"account/rateLimits/read"'*) ;; *) exit 1 ;; esac
"""

@Test func selectedPathPrependsSiblingBinAndCompletesHandshake() async throws {
    let fake = try FakeInstallation()
    defer { fake.remove() }
    try fake.script("codex", "#!/usr/bin/env node\n")
    try fake.script("node", """
    #!/bin/sh
    shift
    \(handshake)
    /bin/dd if=/dev/zero bs=1024 count=100 >&2 2>/dev/null
    printf '%s\\n' '{"method":"notice","id":2}' '{"id":99,"result":{}}' '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":28}}}}'
    """)
    let client = CodexClient(environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(3))
    await #expect(throws: LimitsFailure.launch) { try await client.read(executable: fake.executable + ".gone") }
    await #expect(throws: LimitsFailure.launch) { try await client.read(executable: nil) }
    let picked = try await client.read(executable: fake.executable)
    #expect(picked.windows.map(\.remaining) == [72])
    let automatic = try await CodexClient(environment: ["PATH": "\(fake.directory.path):/usr/bin:/bin"]).read(executable: nil)
    #expect(automatic.windows.map(\.remaining) == [72])
    try FileManager.default.removeItem(at: fake.directory.appendingPathComponent("node"))
    let withoutNode = CodexClient(environment: [:], timeout: .seconds(3))
    await #expect(throws: LimitsFailure.launch) { try await withoutNode.read(executable: fake.executable) }
}

@Test(arguments: [
    (#"{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"}}"#, LimitsFailure.authorization),
    (#"{"error":{"code":-32601,"message":"Method not found"}}"#, .incompatible),
    (#"{"error":{"code":-32603,"message":"Remote request failed"}}"#, .temporary),
    (#"{"result":{"rateLimits":null}}"#, .unavailable)
])
func serverErrorsUseVerifiedAuthorizationSignal(_ payload: String, _ expected: LimitsFailure) async throws {
    let fake = try FakeInstallation()
    defer { fake.remove() }
    try fake.script("codex", """
    #!/bin/sh
    \(handshake)
    printf '%s\\n' '{"id":2,\(payload.dropFirst())'
    """)
    await #expect(throws: expected) {
        try await CodexClient(timeout: .seconds(3)).read(executable: fake.executable)
    }
}

@Test(arguments: [false, true])
func timeoutAndCancellationStopProcessGroup(_ cancel: Bool) async throws {
    let fake = try FakeInstallation()
    defer { fake.remove() }
    try fake.script("codex", """
    #!/bin/sh
    trap '' TERM
    /bin/sleep 120 &
    printf '%s %s\\n' "$$" "$!" > "$PID_FILE"
    wait
    """)
    // Leave room for cold process launch on macOS before testing teardown.
    let client = CodexClient(environment: ["PID_FILE": fake.pidFile.path], timeout: cancel ? .seconds(6) : .seconds(3))
    let task = Task { try await client.read(executable: fake.executable) }
    let deadline = ContinuousClock.now + .seconds(4)
    var pids: [pid_t] = []
    while pids.count != 2 && ContinuousClock.now < deadline {
        if let text = try? String(contentsOf: fake.pidFile, encoding: .utf8) {
            pids = text.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        }
        if pids.count != 2 { try await Task.sleep(for: .milliseconds(10)) }
    }
    if cancel { task.cancel() }
    if cancel { await #expect(throws: CancellationError.self) { try await task.value } }
    else { await #expect(throws: LimitsFailure.temporary) { try await task.value } }
    try #require(pids.count == 2)
    for pid in pids {
        let end = ContinuousClock.now + .seconds(1)
        while kill(pid, 0) == 0 && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }
}
