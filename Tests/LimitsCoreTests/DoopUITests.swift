import Foundation
import Testing
@testable import LimitsCore

@Test(arguments: [
    (72, 64, false, false, false),
    (16, 31, false, false, false),
    (15, 31, false, true, false),
    (0, 30, false, true, true),
    (54, 64, true, false, false),
    (54, 24, true, false, true)
])
func menuBarQuotaThresholds(short: Int, week: Int, tomorrow: Bool, shortCritical: Bool, weekCritical: Bool) throws {
    let now = Date(timeIntervalSince1970: 46_800)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3 * 3600))
    // At 16:00 locally, a reset eight hours away is already tomorrow.
    let reset = tomorrow ? 75_600.0 : 75_599.0
    let snapshot = QuotaSnapshot(windows: [
        QuotaWindow(id: .primary, remaining: Double(week), durationMinutes: 10_080,
                    reset: Date(timeIntervalSince1970: reset)),
        QuotaWindow(id: .secondary, remaining: Double(short), durationMinutes: 300, reset: nil)
    ], receivedAt: now)
    let view = MenuPresentation(snapshot: snapshot, failure: nil, isRefreshing: false, retryAt: nil,
                                now: now, calendar: calendar)

    #expect(view.shortWindow?.percent == "\(short)%")
    #expect(view.shortWindow?.isCritical == shortCritical)
    #expect(view.rows[1].isCritical == weekCritical)
    #expect(view.visibleWeek?.percent == (tomorrow || weekCritical ? "\(week)%" : nil))
    #expect(view.weekResetsTomorrow == tomorrow)
}

@Test(arguments: [0.0, 0.25, 1.0])
func hidesFiveHourQuotaOnlyInMenuBarWhenWeekIsExhausted(weekRemaining: Double) {
    let now = Date(timeIntervalSince1970: 0)
    let snapshot = QuotaSnapshot(windows: [
        QuotaWindow(id: .primary, remaining: 12, durationMinutes: 300, reset: now.addingTimeInterval(3600)),
        QuotaWindow(id: .secondary, remaining: weekRemaining, durationMinutes: 10_080,
                    reset: now.addingTimeInterval(90_900))
    ], receivedAt: now)
    let view = MenuPresentation(snapshot: snapshot, failure: nil, isRefreshing: false, retryAt: nil, now: now)

    #expect(view.shortWindow?.percent == (weekRemaining == 0 ? nil : "12%"))
    #expect(view.rows.map(\.id) == ["five-hours", "week"])
    #expect(view.rows.first?.percent == "12%")
    #expect(view.visibleWeek?.remaining == weekRemaining)
    #expect(view.visibleWeek?.resetCountdown == "1 д 1 ч")
}
