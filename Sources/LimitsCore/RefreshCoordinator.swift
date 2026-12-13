import Foundation
import Observation

public protocol RefreshClock: Sendable {
    var now: Date { get }
    func sleep(until deadline: Date) async throws
}

public struct SystemRefreshClock: RefreshClock {
    public init() {}
    public var now: Date { Date() }
    public func sleep(until deadline: Date) async throws {
        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
    }
}

@MainActor @Observable
public final class RefreshCoordinator {
    public private(set) var snapshot: QuotaSnapshot?
    public private(set) var failure: LimitsFailure?
    public private(set) var isRefreshing = false
    public private(set) var retryAt: Date?
    public private(set) var executable: String?

    @ObservationIgnored private let client: any LimitsReading
    @ObservationIgnored private let clock: any RefreshClock
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var periodicAt: Date?
    @ObservationIgnored private var resetAt: Date?
    @ObservationIgnored private var retryIndex = 0
    @ObservationIgnored private var pathChanged = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopped = false

    public init(client: any LimitsReading, clock: any RefreshClock = SystemRefreshClock(), executable: String? = nil) {
        self.client = client
        self.clock = clock
        self.executable = executable
    }

    public func start() {
        guard !started else { return }
        started = true
        begin()
    }

    public func refreshNow() { begin() }

    public func selectExecutable(_ path: String) {
        guard !stopped else { return }
        executable = path
        retryIndex = 0
        retryAt = nil
        if let request {
            pathChanged = true
            request.cancel()
        } else {
            begin()
        }
    }

    public func didWake() { automaticTick() }

    public func shutdown() async {
        stopped = true
        timer?.cancel()
        timer = nil
        let active = request
        active?.cancel()
        await active?.value
    }

    var automaticDeadline: Date? {
        guard !stopped, request == nil, failure?.pausesAutomaticUpdates != true else { return nil }
        if let retryAt { return retryAt }
        return [periodicAt, resetAt].compactMap { $0 }.min()
    }

    private func automaticTick() {
        guard let deadline = automaticDeadline else { return }
        if deadline <= clock.now { begin() }
        else { armTimer() }
    }

    private func armTimer() {
        timer?.cancel()
        timer = nil
        guard let deadline = automaticDeadline else { return }
        timer = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
                try Task.checkCancellation()
                self?.automaticTick()
            } catch {}
        }
    }

    private func begin() {
        guard request == nil, !stopped else { return }
        timer?.cancel()
        timer = nil
        let start = clock.now
        let resetDuringRequest = resetAt.flatMap { $0 > start ? $0 : nil }
        let path = executable
        isRefreshing = true
        request = Task { [weak self, client] in
            let result: Result<QuotaSnapshot, LimitsFailure>
            do { result = .success(try await client.read(executable: path)) }
            catch let failure as LimitsFailure { result = .failure(failure) }
            catch { result = .failure(.temporary) }
            self?.finish(result, upcomingReset: resetDuringRequest)
        }
    }

    private func finish(_ result: Result<QuotaSnapshot, LimitsFailure>, upcomingReset: Date?) {
        request = nil
        if stopped { isRefreshing = false; return }
        if pathChanged {
            pathChanged = false
            begin()
            return
        }
        isRefreshing = false
        let now = clock.now
        periodicAt = now.addingTimeInterval(300)
        // A request already running at reset may have read the older window.
        // If a retry is needed, that retry doubles as the deferred refresh.
        let deferredReset = upcomingReset.map { $0 <= now } ?? false
        switch result {
        case .success(let value):
            snapshot = value
            failure = nil
            retryIndex = 0
            retryAt = nil
        case .failure(let error):
            failure = error
            if error == .temporary {
                let pauses: [TimeInterval] = [300, 600, 1200, 1800]
                retryAt = now.addingTimeInterval(pauses[retryIndex])
                retryIndex = min(retryIndex + 1, pauses.count - 1)
            } else {
                retryIndex = 0
                retryAt = nil
            }
        }
        resetAt = snapshot?.windows.compactMap(\.reset).filter { $0 > now }.min()
        if deferredReset && failure?.pausesAutomaticUpdates != true && retryAt == nil { begin() }
        else { armTimer() }
    }
}
