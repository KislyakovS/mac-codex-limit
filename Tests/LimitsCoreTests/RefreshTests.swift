import Foundation
import Testing
@testable import LimitsCore

private final class ManualClock: RefreshClock, @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    var now: Date { lock.withLock { Date(timeIntervalSince1970: seconds) } }
    func advance(to seconds: TimeInterval) { lock.withLock { self.seconds = seconds } }
    func sleep(until deadline: Date) async throws {
        while now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    }
}

private actor ManualClient: LimitsReading {
    private var pending: [CheckedContinuation<QuotaSnapshot, any Error>] = []
    private(set) var paths: [String?] = []
    private(set) var maxActive = 0
    func read(executable: String?) async throws -> QuotaSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            paths.append(executable)
            pending.append(continuation)
            maxActive = max(maxActive, pending.count)
        }
    }
    func finish(_ result: Result<QuotaSnapshot, LimitsFailure>) {
        if pending.isEmpty { Issue.record("No active request to finish"); return }
        pending.removeFirst().resume(with: result.mapError { $0 as any Error })
    }
    var calls: Int { paths.count }
}

@MainActor private func until(_ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let end = ContinuousClock.now + .seconds(2)
    while !(await condition()) {
        try #require(ContinuousClock.now < end, "Timed out waiting for coordinator", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(2))
    }
}

private func result(at time: TimeInterval, remaining: Double = 72, reset: TimeInterval? = nil) -> Result<QuotaSnapshot, LimitsFailure> {
    .success(.init(windows: [.init(id: .primary, remaining: remaining, durationMinutes: 300,
                                  reset: reset.map(Date.init(timeIntervalSince1970:)))], receivedAt: Date(timeIntervalSince1970: time)))
}

@Test @MainActor func periodicManualAndResetReadWithoutInventingNewQuota() async throws {
    let clock = ManualClock(), client = ManualClient()
    let model = RefreshCoordinator(client: client, clock: clock)
    model.start()
    try await until { await client.calls == 1 }
    await client.finish(result(at: 0))
    try await until { !model.isRefreshing }
    #expect(model.automaticDeadline?.timeIntervalSince1970 == 300)
    clock.advance(to: 300) // Fires through the scheduled timer, not an explicit wake.
    try await until { await client.calls == 2 }
    await client.finish(result(at: 300, reset: 460))
    try await until { !model.isRefreshing }
    clock.advance(to: 380)
    model.refreshNow()
    #expect(model.isRefreshing)
    try await until { await client.calls == 3 }
    #expect(model.snapshot?.receivedAt.timeIntervalSince1970 == 300)
    await client.finish(result(at: 380, reset: 460))
    try await until { !model.isRefreshing }
    #expect(model.snapshot?.receivedAt.timeIntervalSince1970 == 380)
    #expect(model.automaticDeadline?.timeIntervalSince1970 == 460)
    clock.advance(to: 460)
    model.didWake()
    try await until { await client.calls == 4 }
    #expect(model.snapshot?.windows.first?.remaining == 72)
    await client.finish(result(at: 460, remaining: 97, reset: 460))
    try await until { !model.isRefreshing }
    #expect(model.snapshot?.windows.first?.remaining == 97)
    #expect(model.automaticDeadline?.timeIntervalSince1970 == 760)
    model.didWake()
    #expect(await client.calls == 4)
    await model.shutdown()
}

@Test @MainActor func resetDuringActiveRequestQueuesOnlyOneFollowUp() async throws {
    let clock = ManualClock(), client = ManualClient()
    let model = RefreshCoordinator(client: client, clock: clock)
    model.start()
    try await until { await client.calls == 1 }
    await client.finish(result(at: 0, reset: 300))
    try await until { !model.isRefreshing }
    clock.advance(to: 299)
    model.refreshNow()
    try await until { await client.calls == 2 }
    clock.advance(to: 600)
    model.didWake()
    model.refreshNow()
    model.didWake()
    #expect(await client.calls == 2)
    await client.finish(result(at: 600, reset: 300))
    try await until { await client.calls == 3 }
    await client.finish(result(at: 600, reset: 300))
    try await until { !model.isRefreshing }
    #expect(model.automaticDeadline?.timeIntervalSince1970 == 900)
    #expect(await client.maxActive == 1)
    await model.shutdown()
}

@Test @MainActor func timeoutsBackOffAndWakeCoalescesMissedTriggers() async throws {
    let clock = ManualClock(), client = ManualClient()
    let model = RefreshCoordinator(client: client, clock: clock)
    model.start()
    try await until { await client.calls == 1 }
    await client.finish(result(at: 0, reset: 100))
    try await until { !model.isRefreshing }
    clock.advance(to: 50)
    model.refreshNow()
    try await until { await client.calls == 2 }
    clock.advance(to: 120) // Crosses reset while in flight; backoff wins.
    var finishedAt: TimeInterval = 120
    for (index, delay): (Int, TimeInterval) in [300.0, 600, 1200, 1800, 1800].enumerated() {
        await client.finish(.failure(.temporary))
        try await until { !model.isRefreshing }
        let due = finishedAt + delay
        #expect(model.retryAt?.timeIntervalSince1970 == due)
        #expect(model.automaticDeadline?.timeIntervalSince1970 == due)
        clock.advance(to: due - 1)
        model.didWake()
        #expect(!model.isRefreshing)
        finishedAt = index == 0 ? due - 1 : due + 300
        clock.advance(to: finishedAt)
        if index == 0 { model.refreshNow() } // One manual request before the retry.
        else { model.didWake() }
        model.didWake()
        model.refreshNow()
        try await until { await client.calls == index + 3 }
    }
    await client.finish(result(at: finishedAt))
    try await until { !model.isRefreshing }
    #expect(model.retryAt == nil)
    #expect(model.failure == nil)
    #expect(model.automaticDeadline?.timeIntervalSince1970 == finishedAt + 300)
    #expect(await client.maxActive == 1)
    await model.shutdown()
}

@Test(arguments: [LimitsFailure.launch, .authorization, .unavailable, .temporary, .incompatible])
@MainActor func errorRecoveryKeepsOnlyCurrentRunSnapshot(_ error: LimitsFailure) async throws {
    let clock = ManualClock(), client = ManualClient()
    let model = RefreshCoordinator(client: client, clock: clock)
    model.start()
    try await until { await client.calls == 1 }
    await client.finish(.failure(error))
    try await until { !model.isRefreshing }
    #expect(model.snapshot == nil)
    #expect(model.failure == error)
    #expect(model.automaticDeadline?.timeIntervalSince1970 == (error.pausesAutomaticUpdates ? nil : 300))
    clock.advance(to: 50)
    model.refreshNow()
    try await until { await client.calls == 2 }
    await client.finish(result(at: 50))
    try await until { !model.isRefreshing }
    let last = model.snapshot
    #expect(last?.receivedAt.timeIntervalSince1970 == 50)
    #expect(model.failure == nil)
    clock.advance(to: 60)
    model.refreshNow()
    try await until { await client.calls == 3 }
    await client.finish(.failure(error))
    try await until { !model.isRefreshing }
    #expect(model.snapshot == last)
    #expect(model.failure == error)
    if error.pausesAutomaticUpdates {
        clock.advance(to: 500)
        model.didWake()
        #expect(await client.calls == 3)
    }
    model.refreshNow()
    try await until { await client.calls == 4 }
    await client.finish(result(at: clock.now.timeIntervalSince1970, remaining: 98))
    try await until { !model.isRefreshing }
    #expect(model.failure == nil)
    #expect(model.snapshot?.windows.first?.remaining == 98)
    await model.shutdown()
    let restarted = RefreshCoordinator(client: client, clock: clock)
    #expect(restarted.snapshot == nil)
}

@Test @MainActor func pathChangeAndQuitWaitForActiveRequestToStop() async throws {
    let clock = ManualClock(), client = ManualClient()
    let model = RefreshCoordinator(client: client, clock: clock, executable: "/missing/codex")
    model.start()
    try await until { await client.calls == 1 }
    model.selectExecutable("/valid/codex")
    #expect(await client.calls == 1)
    await client.finish(result(at: 0)) // A result from the obsolete path must not publish.
    try await until { await client.calls == 2 }
    #expect(model.snapshot == nil)
    #expect(await client.paths == ["/missing/codex", "/valid/codex"])
    var shutdownFinished = false
    let quit = Task { @MainActor in
        await model.shutdown()
        shutdownFinished = true
    }
    await Task.yield()
    #expect(!shutdownFinished)
    await client.finish(.failure(.temporary))
    await quit.value
    #expect(shutdownFinished)
    #expect(!model.isRefreshing)
    #expect(model.automaticDeadline == nil)
    #expect(await client.maxActive == 1)
}
