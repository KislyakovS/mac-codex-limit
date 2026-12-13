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
    #expect(single.title == "— 72%")
    #expect(single.rows.count == 1)
    #expect(single.rows.first?.reset == nil)
    let quota = try decode(#"{"rateLimits":{"primary":{"usedPercent":28,"windowDurationMins":1555,"resetsAt":3600},"secondary":{"usedPercent":66,"windowDurationMins":10080,"resetsAt":86400}}}"#)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3 * 3600))
    let local = MenuPresentation(snapshot: quota, failure: nil, isRefreshing: false, retryAt: nil,
                                 now: Date(timeIntervalSince1970: 0), calendar: calendar)
    #expect(local.title == "1д 1ч 55м 72% · 7д 34%")
    #expect(local.rows[0].reset == "04:00")
    #expect(local.rows[1].reset?.contains("03:00") == true)
    #expect(local.rows[1].reset != "03:00")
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
    case .temporary: "Не удалось обновить лимиты. Следующая попытка в"
    case .incompatible: "Эта версия Codex CLI несовместима"
    }
    #expect(empty.status.hasPrefix(expected))
    #expect(stale.status.hasPrefix(expected))
    #expect(empty.title == "Codex —")
    #expect(empty.lastSuccess == nil)
    #expect(empty.rows.isEmpty)
    #expect(start.title == "Codex …")
    #expect(stale.title == "5ч 72%*")
    #expect(stale.isStale)
    #expect(stale.lastSuccess == fresh.lastSuccess)
    #expect(fresh.title == "5ч 72%")
}
