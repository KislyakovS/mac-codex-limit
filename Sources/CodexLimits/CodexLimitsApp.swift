import AppKit
import LimitsCore
import Observation
import SwiftUI

@main
enum CodexLimitsApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor @Observable
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let pathKey = "CodexExecutablePath"
    let coordinator = RefreshCoordinator(client: CodexClient(), executable: UserDefaults.standard.string(forKey: pathKey))
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var popover: NSPopover?
    @ObservationIgnored private var clickMonitors: [Any] = []
    @ObservationIgnored private var countdownTimer: Timer?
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
        if let button = statusItem.button {
            button.image = Brand.mark
            button.imagePosition = .imageLeft
            button.target = self
            button.action = #selector(togglePopover)
        }
        observeStatus()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSCalendarDayChanged, .NSSystemClockDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
        }
        coordinator.start()
    }

    private func observeStatus() {
        withObservationTracking {
            let view = presentation
            if let button = statusItem.button { StatusReadout.update(button, with: view) }
            updateCountdownTimer(needed: view.shortWindow?.resetCountdown != nil || view.visibleWeek?.resetCountdown != nil)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStatus() }
        }
    }

    private func updateCountdownTimer(needed: Bool) {
        guard needed, !quitting else {
            countdownTimer?.invalidate()
            countdownTimer = nil
            return
        }
        guard countdownTimer == nil else { return }
        // Refresh the displayed countdown without requesting a new quota snapshot.
        let timer = Timer(timeInterval: 30, target: self, selector: #selector(tickCountdown(_:)),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    @objc private func tickCountdown(_ timer: Timer) { clockRevision &+= 1 }

    @objc private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem.button else { return }

        // Measure the new content before AppKit chooses an edge. Replacing the
        // host on a previously shown popover can reuse its old placement.
        let popup = NSPopover()
        let host = NSHostingController(rootView: LimitsPopover(delegate: self))
        host.sizingOptions.insert(.preferredContentSize)
        popup.contentViewController = host
        popup.contentSize = host.sizeThatFits(in: CGSize(width: LimitsPopover.width, height: .greatestFiniteMagnitude))
        popup.behavior = .transient
        popup.delegate = self
        popover = popup
        popup.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if popup.isShown { monitorOutsideClicks() }
    }

    func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, popover === closed {
            stopMonitoringClicks()
            popover = nil
        }
    }

    private func monitorOutsideClicks() {
        stopMonitoringClicks()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Local events cover this app; global events cover the desktop and other apps.
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            self?.closePopoverIfOutside(point)
            return event
        }) {
            clickMonitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.closePopoverIfOutside(NSEvent.mouseLocation)
        }) {
            clickMonitors.append(global)
        }
    }

    private func closePopoverIfOutside(_ point: NSPoint) {
        guard let popover, popover.isShown else { return }
        if popover.contentViewController?.view.window?.frame.contains(point) == true { return }
        // Let the status button toggle the popover itself on mouse-up.
        if let button = statusItem.button, let window = button.window,
           window.convertToScreen(button.convert(button.bounds, to: nil)).contains(point) { return }
        popover.performClose(nil)
    }

    private func stopMonitoringClicks() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors.removeAll()
    }

    @objc nonisolated private func didWake() {
        Task { @MainActor in
            clockRevision &+= 1
            coordinator.didWake()
        }
    }

    @objc nonisolated private func clockChanged() { didWake() }

    func chooseExecutable() {
        popover?.performClose(nil)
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
        updateCountdownTimer(needed: false)
        stopMonitoringClicks()
        Task {
            await coordinator.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
