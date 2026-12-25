import Foundation
import Darwin
import AppKit
import UserNotifications

/// A lease excludes *new* workers, including MCP processes outside the GUI.
/// Release it only after the protected configuration/update operation ends.
final class WorkActivityLease {
    private var descriptor: Int32
    init(root: URL) throws {
        descriptor = try EngineConfiguration(root: root).lockJob()
        do {
            try ComparisonStore(root: root).recoverInterrupted()
            guard try !ComparisonStore(root: root).recent().contains(where: {
                $0.runs.contains { ["running", "waiting"].contains($0.status) }
            }) else { throw FawalyError.invalid("A comparison is still active. Wait for it to finish.") }
        } catch { release(lock: descriptor); descriptor = -1; throw error }
    }
    deinit { if descriptor >= 0 { release(lock: descriptor) } }
}

@MainActor
final class WorkshopLifecycle: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static weak var model: AppModel?
    static var allowQuitOnce = false
    static var showWorkshop: (() -> Void)?
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        // macOS ignores a request to quit while a sheet is open, also from a newer copy
        // that takes this one's place. applicationShouldTerminate still protects running work.
        NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            Task { @MainActor in window?.sheets.forEach { $0.preventsApplicationTerminationWhenModal = false } }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        Self.model?.requestedPage = .worklog
        Self.showWorkshop?()
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        if Self.allowQuitOnce { Self.allowQuitOnce = false; return .terminateNow }
        // The updater already owns the exclusive lease; workers cannot start.
        if model.updates.installationPending { return .terminateNow }
        // Long work has a process of its own and goes on without the app.
        if model.onlyLongWorkRuns, !model.busy, !model.setup.busy { return .terminateNow }
        do {
            let lease = try WorkActivityLease(root: model.dataDirectory)
            withExtendedLifetime(lease) {}
            if !model.busy && !model.setup.busy { return .terminateNow }
        } catch { /* A worker/setup process still owns an engine lease. */ }
        model.requestedPage = .worklog
        Self.showWorkshop?()
        model.confirmQuit = true
        sender.activate(ignoringOtherApps: true)
        sender.windows.first(where: { $0.identifier?.rawValue == "workshop" })?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }
}
