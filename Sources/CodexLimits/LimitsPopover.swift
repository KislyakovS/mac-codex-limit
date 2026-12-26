import AppKit
import LimitsCore
import SwiftUI

@MainActor
enum Brand {
    static let mark: NSImage = {
        let url = Bundle.main.url(forResource: "OpenAIMark", withExtension: "svg")
            ?? Bundle.module.url(forResource: "OpenAIMark", withExtension: "svg")
        let image = url.flatMap { NSImage(contentsOf: $0) } ?? NSImage()
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        return image
    }()

    static let critical = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
}

@MainActor
enum StatusReadout {
    static func update(_ button: NSStatusBarButton, with view: MenuPresentation) {
        let title = NSMutableAttributedString(string: "")
        func append(_ text: String, size: CGFloat = 13, color: NSColor? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            ]
            if let color { attributes[.foregroundColor] = color }
            title.append(NSAttributedString(string: text, attributes: attributes))
        }
        // The native button adds only a narrow gap after the template image.
        append("\u{2004}")
        var description = "Лимиты Codex"
        if let short = view.shortWindow {
            append(short.percent,
                   color: short.isCritical ? Brand.critical : short.remaining == nil ? .secondaryLabelColor : nil)
            description += ". 5 часов: \(short.remaining == nil ? "нет данных" : short.percent)"
            if let countdown = short.resetCountdown {
                append("\u{2002}\(countdown)", size: 10)
                description += ", до сброса \(countdown)"
            }
        }
        if let week = view.visibleWeek {
            if view.shortWindow != nil { append("  │  ", size: 10, color: .tertiaryLabelColor) }
            append(week.percent, color: week.isCritical ? Brand.critical : nil)
            description += ". 7 дней: \(week.percent)"
            if let countdown = week.resetCountdown {
                append("\u{2002}\(countdown)", size: 10)
                description += ", до сброса \(countdown)"
            }
            if view.weekResetsTomorrow {
                append(" ")
                let attachment = NSTextAttachment()
                attachment.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
                attachment.bounds = CGRect(x: 0, y: -1, width: 11, height: 11)
                title.append(NSAttributedString(attachment: attachment))
                description += ", сброс завтра"
            }
        }
        if view.isStale {
            append(" *", size: 11)
            description += ". Данные устарели"
        }
        button.attributedTitle = title
        button.setAccessibilityLabel(description)
        button.toolTip = description
    }
}

struct LimitsPopover: View {
    static let width: CGFloat = 312

    let delegate: AppDelegate

    var body: some View {
        let view = delegate.presentation
        VStack(alignment: .leading, spacing: 0) {
            Label {
                Text("Лимиты Codex").font(.system(size: 16, weight: .semibold))
            } icon: {
                Image(nsImage: Brand.mark).accessibilityHidden(true)
            }
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 14)

            Text("Остаток лимитов")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(view.rows) { QuotaRow(row: $0) }
            }
            .padding(.bottom, 12)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                if let lastSuccess = view.lastSuccess {
                    Text("Обновлено: \(lastSuccess)")
                }
                if view.isStale { Text("Данные устарели").fontWeight(.semibold) }
                if view.hasError || (!view.isRefreshing && view.lastSuccess == nil) { Text(view.status) }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
            .padding(.bottom, 4)

            VStack(spacing: 0) {
                Button(action: delegate.coordinator.refreshNow) {
                    HStack {
                        Text("Обновить сейчас")
                        Spacer(minLength: 8)
                        if view.isRefreshing {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .controlSize(.mini)
                                .frame(width: 16, height: 16)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityValue(view.isRefreshing ? "Обновление…" : "")
                .disabled(view.isRefreshing)
                Button("Настроить путь к Codex…", action: delegate.chooseExecutable)
                Button("Выйти") { NSApp.terminate(nil) }
            }
            .buttonStyle(PopoverActionStyle())
            .padding(.horizontal, -8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct QuotaRow: View {
    let row: MenuPresentation.Row

    private var tone: Color {
        if row.isCritical { return Color(nsColor: Brand.critical) }
        return row.remaining == nil ? .secondary : .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.label)
                Spacer()
                Text(row.percent).monospacedDigit().foregroundStyle(tone)
                    .accessibilityLabel(row.remaining == nil ? "Нет данных" : row.percent)
            }
            .font(.system(size: 13, weight: .semibold))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.16))
                    if let remaining = row.remaining {
                        Capsule().fill(tone).frame(width: geometry.size.width * remaining / 100)
                    }
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
            if let reset = row.reset {
                Text(reset).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PopoverActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Action(configuration: configuration)
    }

    private struct Action: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13))
                .foregroundStyle(isEnabled ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .padding(.horizontal, 8)
                .background(configuration.isPressed || (isEnabled && isHovered) ? Color.primary.opacity(0.10) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}
