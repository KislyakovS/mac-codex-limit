import AppKit
import LimitsCore
import Observation
import SwiftUI

@main
struct CodexLimitsApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            let view = delegate.presentation
            ForEach(view.rows) { row in
                Text(row.reset.map { "\(row.summary) — сброс в \($0)" } ?? row.summary)
            }
            if !view.rows.isEmpty { Divider() }
            Text("Последнее успешное обновление: \(view.lastSuccess ?? "—")")
            if view.isStale { Text("Данные устарели") }
            Text(view.status)
            if delegate.coordinator.failure != nil && delegate.coordinator.isRefreshing { Text("Обновление…") }
            Divider()
            Button("Обновить сейчас") { delegate.coordinator.refreshNow() }
                .disabled(delegate.coordinator.isRefreshing)
            Button("Настроить путь к Codex…", action: delegate.chooseExecutable)
            Divider()
            Button("Выйти") { NSApp.terminate(nil) }
        } label: {
            Text(delegate.presentation.title)
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor @Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let pathKey = "CodexExecutablePath"
    let coordinator = RefreshCoordinator(client: CodexClient(), executable: UserDefaults.standard.string(forKey: pathKey))
    private var clockRevision = 0
    private var panel: NSOpenPanel?
    private var quitting = false

    var presentation: MenuPresentation {
        // Refresh local dates even if automatic requests are paused.
        _ = clockRevision
        return MenuPresentation(snapshot: coordinator.snapshot, failure: coordinator.failure,
                                isRefreshing: coordinator.isRefreshing, retryAt: coordinator.retryAt)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSCalendarDayChanged, .NSSystemClockDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
        }
        coordinator.start()
    }

    @objc nonisolated private func didWake() {
        Task { @MainActor in
            clockRevision &+= 1
            coordinator.didWake()
        }
    }

    @objc nonisolated private func clockChanged() { didWake() }

    func chooseExecutable() {
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let picker = NSOpenPanel()
        picker.title = "Настроить путь к Codex"
        picker.message = "Выберите исполняемый файл Codex CLI. В Терминале с активным nvm путь покажет команда `command -v codex`."
        picker.prompt = "Проверить"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        // nvm installs codex as a symlink; retain the bin directory so the
        // launcher finds its sibling node, rather than resolving the symlink.
        picker.resolvesAliases = false
        if let path = coordinator.executable {
            picker.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        }
        panel = picker
        NSApp.activate()
        picker.begin { [weak self] result in
            guard let self else { return }
            self.panel = nil
            guard result == .OK, let path = picker.url?.path else { return }
            UserDefaults.standard.set(path, forKey: Self.pathKey)
            self.coordinator.selectExecutable(path)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        Task {
            await coordinator.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
