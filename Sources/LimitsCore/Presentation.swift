import Foundation

public struct MenuPresentation {
    public struct Row: Identifiable {
        public let id: QuotaWindow.Position
        public let summary: String
        public let reset: String?
    }

    public let title: String
    public let rows: [Row]
    public let lastSuccess: String?
    public let status: String
    public let isStale: Bool

    public init(snapshot: QuotaSnapshot?, failure: LimitsFailure?, isRefreshing: Bool, retryAt: Date?,
                now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        func timestamp(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ru_RU")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.timeStyle = .short
            formatter.dateStyle = calendar.isDate(now, inSameDayAs: date) ? .none : .short
            return formatter.string(from: date)
        }
        isStale = snapshot != nil && failure != nil
        rows = snapshot?.windows.map { window in
            let summary = "\(Self.duration(window.durationMinutes)) \(Int(window.remaining.rounded()))%"
            return Row(id: window.id, summary: summary, reset: window.reset.map(timestamp))
        } ?? []
        lastSuccess = snapshot.map { timestamp($0.receivedAt) }
        if rows.isEmpty {
            title = isRefreshing ? "Codex …" : "Codex —"
        } else {
            title = rows.map(\.summary).joined(separator: " · ") + (isStale ? "*" : "")
        }
        switch failure {
        case .launch:
            status = "Не удалось запустить Codex CLI. Проверьте путь и установку Node."
        case .authorization:
            status = "Войдите в Codex: выполните `codex login` в Терминале."
        case .unavailable:
            status = "Codex не вернул данные об основной квоте."
        case .temporary:
            if let retryAt {
                status = "Не удалось обновить лимиты. Следующая попытка в \(timestamp(retryAt))."
            } else {
                status = "Не удалось обновить лимиты."
            }
        case .incompatible:
            status = "Эта версия Codex CLI несовместима с приложением."
        case nil:
            status = isRefreshing ? "Обновление…" : (snapshot == nil ? "Ожидание обновления" : "Данные актуальны")
        }
    }

    private static func duration(_ minutes: Int?) -> String {
        guard let minutes else { return "—" }
        let components = [(minutes / 1440, "д"), (minutes % 1440 / 60, "ч"), (minutes % 60, "м")]
        return components.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
    }
}
