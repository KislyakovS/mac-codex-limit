import Foundation

public struct MenuPresentation {
    public struct Row: Identifiable {
        public let id: String
        public let label: String
        public let remaining: Double?
        public let reset: String?
        public let resetCountdown: String?
        public let isCritical: Bool

        public var percent: String { remaining.map { "\(Self.rounded($0))%" } ?? "—" }

        fileprivate static func rounded(_ remaining: Double) -> Int { Int(remaining.rounded()) }
    }

    public let shortWindow: Row
    public let visibleWeek: Row?
    public let weekResetsTomorrow: Bool
    public let rows: [Row]
    public let lastSuccess: String?
    public let status: String
    public let hasError: Bool
    public let isStale: Bool
    public let isRefreshing: Bool

    public init(snapshot: QuotaSnapshot?, failure: LimitsFailure?, isRefreshing: Bool, retryAt: Date?,
                now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"

        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)
        func isTomorrow(_ date: Date) -> Bool {
            tomorrow.map { calendar.isDate($0, inSameDayAs: date) } ?? false
        }
        func timestamp(_ date: Date) -> String {
            let time = formatter.string(from: date)
            if calendar.isDate(date, inSameDayAs: now) { return time }
            formatter.dateFormat = "dd.MM.yyyy"
            let day = formatter.string(from: date)
            formatter.dateFormat = "HH:mm"
            return "\(day) в \(time)"
        }
        func resetLabel(_ date: Date) -> String {
            let time = formatter.string(from: date)
            if calendar.isDate(date, inSameDayAs: now) { return "Сброс сегодня в \(time)" }
            if isTomorrow(date) { return "Сброс завтра в \(time)" }
            return "Сброс \(timestamp(date))"
        }
        func row(_ window: QuotaWindow?, id: String, label: String, threshold: Int? = nil) -> Row {
            let isCritical = if let window, let threshold { Row.rounded(window.remaining) <= threshold } else { false }
            let reset = window?.reset
            let countdown = reset.flatMap { date -> String? in
                let seconds = date.timeIntervalSince(now)
                guard isCritical, seconds > 0,
                      let minutes = Int(exactly: (seconds / 60).rounded(.up)) else { return nil }
                let components = [(minutes / 60, "ч"), (minutes % 60, "м")]
                return components.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
            }
            return Row(id: id, label: label, remaining: window?.remaining,
                       reset: reset.map(resetLabel), resetCountdown: countdown, isCritical: isCritical)
        }

        let windows = snapshot?.windows ?? []
        let short = windows.first { $0.durationMinutes == 300 }
        let week = windows.first { $0.durationMinutes == 10_080 }
        let shortRow = row(short, id: "five-hours", label: "5 часов", threshold: 15)
        let weekRow = row(week, id: "week", label: "7 дней", threshold: 30)
        let resetsTomorrow = week?.reset.map(isTomorrow) ?? false
        shortWindow = shortRow
        visibleWeek = weekRow.isCritical || resetsTomorrow ? weekRow : nil
        weekResetsTomorrow = resetsTomorrow

        // The CLI's positions do not guarantee duration. Keep other valid windows
        // in the details instead of presenting them as five-hour or weekly quotas.
        let otherRows = windows.filter { $0.id != short?.id && $0.id != week?.id }.map {
            row($0, id: $0.id.rawValue, label: Self.duration($0.durationMinutes, position: $0.id))
        }
        rows = [shortRow, weekRow] + otherRows
        lastSuccess = snapshot.map { timestamp($0.receivedAt) }
        hasError = failure != nil
        isStale = snapshot != nil && failure != nil
        self.isRefreshing = isRefreshing
        switch failure {
        case .launch:
            status = "Не удалось запустить Codex CLI. Проверьте путь и установку Node."
        case .authorization:
            status = "Войдите в Codex: выполните `codex login` в Терминале."
        case .unavailable:
            status = "Codex не вернул данные об основной квоте."
        case .temporary:
            if let retryAt {
                status = "Не удалось обновить лимиты. Следующая попытка: \(timestamp(retryAt))."
            } else {
                status = "Не удалось обновить лимиты."
            }
        case .incompatible:
            status = "Эта версия Codex CLI несовместима с приложением."
        case nil:
            status = isRefreshing ? "Обновление…" : (snapshot == nil ? "Ожидание обновления" : "Данные актуальны")
        }
    }

    private static func duration(_ minutes: Int?, position: QuotaWindow.Position) -> String {
        guard let minutes else { return position == .primary ? "Основное окно" : "Дополнительное окно" }
        return minutesLabel(minutes)
    }

    private static func minutesLabel(_ minutes: Int) -> String {
        let components = [(minutes / 1440, "д"), (minutes % 1440 / 60, "ч"), (minutes % 60, "м")]
        return components.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}
