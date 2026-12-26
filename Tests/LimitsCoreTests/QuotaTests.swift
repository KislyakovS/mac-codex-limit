import Foundation
import Testing
@testable import LimitsCore

private func decode(_ json: String) throws -> QuotaSnapshot {
    try WireProtocol.snapshot(from: WireProtocol.object(from: Data(json.utf8)), receivedAt: Date(timeIntervalSince1970: 0))
}

@Test func verifiedResponseShape() throws {
    let url = try #require(Bundle.module.url(forResource: "rate-limits-0.175.0", withExtension: "json", subdirectory: "Fixtures"))
    let envelope = try WireProtocol.object(from: Data(contentsOf: url))
    let result = try WireProtocol.result(from: envelope, isQuotaRequest: true)
    let quota = try WireProtocol.snapshot(from: result, receivedAt: .distantPast)
    #expect(quota.windows.map(\.remaining) == [72, 34])
    #expect(quota.windows.map(\.durationMinutes) == [300, 10080])
    #expect(quota.windows.first?.reset == Date(timeIntervalSince1970: 1900000000))
    #expect(quota.receivedAt == .distantPast)
}

@Test func quotaSelectionUsesOnlyCodexOrFallback() throws {
    let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":10}},"rateLimitsByLimitId":{"extra":{"primary":{"usedPercent":20}},"codex":{"primary":{"usedPercent":30}}}}"#)
    #expect(quota.windows.map(\.remaining) == [70])
    let fallback = try decode(#"{"rateLimits":{"primary":{"usedPercent":10}},"rateLimitsByLimitId":{"extra":{"primary":{"usedPercent":20}}}}"#)
    #expect(fallback.windows.map(\.remaining) == [90])
    for bucket in ["{}", "null", #"{"primary":null,"secondary":null}"#] {
        #expect(throws: LimitsFailure.unavailable) {
            try decode(#"{"rateLimits":{"primary":{"usedPercent":10}},"rateLimitsByLimitId":{"codex":\#(bucket)}}"#)
        }
    }
    #expect(throws: LimitsFailure.incompatible) {
        try decode(#"{"rateLimits":{"primary":{"usedPercent":10}},"rateLimitsByLimitId":{"codex":[]}}"#)
    }
    #expect(throws: LimitsFailure.unavailable) {
        try decode(#"{"rateLimitsByLimitId":{"extra":{"primary":{"usedPercent":20}}}}"#)
    }
}

@Test func partialWindowsKeepPrecisionAndIgnoreInvalidUsage() throws {
    for usage in ["101", "-1", "true", #""10""#, "null"] {
        let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":\#(usage)},"secondary":{"usedPercent":28.25}}}"#)
        #expect(quota.windows.count == 1)
        #expect(quota.windows.first?.id == .secondary)
        #expect(quota.windows.first?.remaining == 71.75)
        #expect(quota.windows.first?.durationMinutes == nil)
        #expect(quota.windows.first?.reset == nil)
        #expect(throws: LimitsFailure.incompatible) {
            try decode(#"{"rateLimits":{"primary":{"usedPercent":\#(usage)}}}"#)
        }
    }
    let boundaries = try decode(#"{"rateLimits":{"primary":{"usedPercent":0},"secondary":{"usedPercent":100}}}"#)
    #expect(boundaries.windows.map(\.remaining) == [100, 0])
}

@Test func menuDisplaysPartialWindowsAndLocalTime() throws {
    let partial = try decode(#"{"rateLimits":{"primary":{"usedPercent":28}}}"#)
    let single = MenuPresentation(snapshot: partial, failure: nil, isRefreshing: false, retryAt: nil)
    #expect(single.shortWindow?.percent == "—")
    #expect(single.rows.last?.label == "Основное окно")
    #expect(single.rows.last?.percent == "72%")
    #expect(single.rows.last?.reset == nil)
    let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":28,"windowDurationMins":1555,"resetsAt":3600},"secondary":{"usedPercent":66,"windowDurationMins":10080,"resetsAt":86400}}}"#)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3 * 3600))
    let local = MenuPresentation(snapshot: quota, failure: nil, isRefreshing: false, retryAt: nil,
                                 now: Date(timeIntervalSince1970: 0), calendar: calendar)
    #expect(local.shortWindow?.remaining == nil)
    #expect(local.visibleWeek?.percent == "34%")
    #expect(local.weekResetsTomorrow)
    #expect(local.rows[1].reset == "Сброс завтра в 03:00")
    #expect(local.rows.last?.label == "1 д 1 ч 55 м")
    #expect(local.rows.last?.reset == "Сброс сегодня в 04:00")
    #expect(Set(local.rows.map(\.id)).count == local.rows.count)
}

@Test func onlyCriticalWindowsWithFutureResetsShowCountdowns() throws {
    let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":85,"windowDurationMins":300,"resetsAt":3601},"secondary":{"usedPercent":70,"windowDurationMins":10080,"resetsAt":90900}}}"#)
    func presentation(_ snapshot: QuotaSnapshot, now: TimeInterval) -> MenuPresentation {
        MenuPresentation(snapshot: snapshot, failure: nil, isRefreshing: false, retryAt: nil,
                         now: Date(timeIntervalSince1970: now))
    }
    let initial = presentation(quota, now: 0)
    #expect(initial.shortWindow?.resetCountdown == "1 ч 1 м")
    #expect(initial.visibleWeek?.resetCountdown == "1 д 1 ч")
    #expect(presentation(quota, now: 3600).shortWindow?.resetCountdown == "1 м")
    #expect(presentation(quota, now: 3601).shortWindow?.resetCountdown == nil)

    let partial = try decode(#"{"rateLimits":{"primary":{"usedPercent":84,"windowDurationMins":300,"resetsAt":3601},"secondary":{"usedPercent":70,"windowDurationMins":10080}}}"#)
    let view = presentation(partial, now: 0)
    #expect(view.shortWindow?.isCritical == false)
    #expect(view.shortWindow?.resetCountdown == nil)
    #expect(view.visibleWeek?.isCritical == true)
    #expect(view.visibleWeek?.resetCountdown == nil)
}

@Test(arguments: [
    (86_340.0, "23 ч 59 м"),
    (86_400.0, "1 д"),
    (88_200.0, "1 д"),
    (183_600.0, "2 д 3 ч")
])
func weeklyCountdownDropsMinutesWhenItShowsDays(seconds: Double, expected: String) throws {
    let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":90,"windowDurationMins":10080,"resetsAt":\#(seconds)}}}"#)
    let view = MenuPresentation(snapshot: quota, failure: nil, isRefreshing: false, retryAt: nil,
                                now: Date(timeIntervalSince1970: 0))
    #expect(view.visibleWeek?.resetCountdown == expected)
}

@Test(arguments: [LimitsFailure.launch, .authorization, .unavailable, .temporary, .incompatible])
func menuShowsEachErrorWithAndWithoutSnapshot(_ error: LimitsFailure) throws {
    let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":28,"windowDurationMins":300}}}"#)
    let empty = MenuPresentation(snapshot: nil, failure: error, isRefreshing: false, retryAt: Date())
    let stale = MenuPresentation(snapshot: quota, failure: error, isRefreshing: true, retryAt: Date())
    let fresh = MenuPresentation(snapshot: quota, failure: nil, isRefreshing: false, retryAt: nil)
    let start = MenuPresentation(snapshot: nil, failure: nil, isRefreshing: true, retryAt: nil)
    let expected: String = switch error {
    case .launch: "Не удалось запустить Codex CLI"
    case .authorization: "Войдите в Codex"
    case .unavailable: "Codex не вернул данные об основной квоте"
    case .temporary: "Не удалось обновить лимиты. Следующая попытка:"
    case .incompatible: "Эта версия Codex CLI несовместима"
    }
    #expect(empty.status.hasPrefix(expected))
    #expect(stale.status.hasPrefix(expected))
    #expect(empty.shortWindow?.percent == "—")
    #expect(empty.lastSuccess == nil)
    #expect(empty.rows.allSatisfy { $0.remaining == nil })
    #expect(start.status == "Обновление…")
    #expect(start.isRefreshing)
    #expect(stale.shortWindow?.percent == "72%")
    #expect(stale.isStale)
    #expect(stale.lastSuccess == fresh.lastSuccess)
    #expect(fresh.shortWindow?.percent == "72%")
    #expect(!fresh.isStale)
}
