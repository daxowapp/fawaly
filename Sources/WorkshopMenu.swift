import AppKit
import SwiftUI
import ServiceManagement

struct WorkshopMenu: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(model.text("الفواعلي", "Fawaly"))
        if let team = model.state.team {
            Text(model.text("الأساسي: ", "Primary: ") + team.primary.label)
        }
        ForEach(model.longWork.filter { [.running, .paused].contains($0.work.state) }) { Text($0.work.title.prefix(40) + ": " + $0.summary(arabic: model.arabic)) }
        Text(model.activeWorkCount > 0
             ? model.text("مهام شغّالة: \(model.activeWorkCount)", "Active work: \(model.activeWorkCount)")
             : model.health?.contains(where: { !$0.advisory }) == true ? model.text("فيه حاجة ناقصة. افتح الورشة.", "Something is missing. Open the workshop.")
             : model.text("الفريق مستعد", "Team ready"))
        Divider()
        Button(model.text("افتح الورشة", "Open workshop")) { show(.home) }.keyboardShortcut("o")
        Button(model.text("المهام والمراجعات", "Tasks & reviews")) { show(.worklog) }
        Button(model.text("فحص جاهزية النظام", "Check the system")) { show(.home); model.openSetupCheck() }
        Button(model.text("الإعدادات", "Settings")) { show(.settings) }
        Divider()
        Button(model.text("إنهاء الفواعلي…", "Quit Fawaly…")) {
            if model.activeWorkCount > 0, !model.onlyLongWorkRuns { show(.worklog); model.confirmQuit = true }
            else { NSApp.terminate(nil) }
        }.keyboardShortcut("q")
    }
    private func show(_ page: AppPage) {
        model.requestedPage = page
        openWindow(id: "workshop")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct WorkshopWindowCommands: Commands {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(model.text("افتح الورشة", "Open workshop")) { openWindow(id: "workshop"); NSApp.activate(ignoringOtherApps: true) }.keyboardShortcut("o")
            Button(model.text("اقفل نافذة الورشة", "Close workshop window")) { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
        }
    }
}

@MainActor enum WorkshopLoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static func setEnabled(_ value: Bool) throws {
        if value { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }
    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
