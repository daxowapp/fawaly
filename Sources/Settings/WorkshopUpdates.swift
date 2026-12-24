import AppKit
import Security
import Sparkle
import SwiftUI

/// Only a Developer ID baseline may replace itself. Ad-hoc recovery builds use
/// the website until the first notarized release has been installed manually.
@MainActor
final class WorkshopUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var checking = false
    @Published private(set) var message: String?
    /// The newer version found in the background, if any.
    @Published private(set) var available: String?
    /// The last look for a newer version got no answer.
    @Published private(set) var unreachable = false
    var found: (String) -> Void = { _ in }
    private var nextLook = Date.distantPast
    private var lease: WorkActivityLease?
    private var controller: SPUStandardUpdaterController?
    @Published private(set) var installationPending = false
    private let root: URL
    var canBegin: () -> Bool = { false }

    init(root: URL) { self.root = root; super.init() }

    static var signedBaseline: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    func check(arabic: Bool) {
        guard Self.signedBaseline else {
            message = arabic ? "نسخة الاسترجاع دي محلية. أول نسخة موثّقة هتتنزّل من موقع الفواعلي؛ بعدها التحديثات الموقّعة هتبقى من هنا." : "This recovery build is local. Install the first notarized release from the Sudo Interns website; signed updates will then be available here."
            return
        }
        guard !checking else { return }
        do {
            guard canBegin() else { throw FawalyError.invalid(arabic ? "استنى إعداد الفريق والمهام يخلصوا الأول." : "Finish setup and active work before updating.") }
            guard try updater().canCheckForUpdates else {
                message = arabic ? "المحدّث بيتجهّز؛ جرّب بعد لحظة." : "The updater is getting ready; try again in a moment."
                return
            }
            lease = try WorkActivityLease(root: root)
            checking = true
            message = nil
            controller?.checkForUpdates(nil)
        } catch { lease = nil; checking = false; message = WorkshopCopy.problem(error, arabic: arabic) }
    }

    /// Asks at launch and a few times a day whether there is a newer version. It downloads and installs nothing.
    func look() {
        guard Self.signedBaseline, !checking, Date() >= nextLook,
              let updater = try? updater(), !updater.sessionInProgress else { return }
        nextLook = Date().addingTimeInterval(6 * 3600)
        updater.checkForUpdateInformation()
    }

    private func updater() throws -> SPUUpdater {
        if let controller { return controller.updater }
        let value = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        // Updates are deliberate. Never download/install on a schedule.
        value.updater.automaticallyChecksForUpdates = false
        value.updater.automaticallyDownloadsUpdates = false
        try value.updater.start()
        controller = value
        return value.updater
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        available = item.displayVersionString
        unreachable = false
        // A check the user started already shows its own window.
        if !checking { found(item.displayVersionString) }
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { available = nil }
    /// Sparkle reports "you have the newest version" as an error too.
    private func note(_ error: Error?) {
        let reply = error.map { $0 as NSError }
        unreachable = reply != nil && !(reply?.domain == "SUSparkleErrorDomain" && [1001, 4007].contains(reply?.code))
        if unreachable { nextLook = Date().addingTimeInterval(3600) }
    }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if updateCheck == .updateInformation { return }
        guard canBegin(), lease != nil else { throw FawalyError.invalid("Finish active work before updating Sudo Interns.") }
    }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        if updateCheck == .updateInformation { return }
        guard lease != nil else { throw FawalyError.invalid("The update no longer has exclusive engine access.") }
    }
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { installationPending = true }
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        // Sparkle may schedule an already installing update for the next quit.
        // Retain the lease in that case so no external MCP worker can start.
        if state.stage == .installing { installationPending = true }
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        note(error)
        if error != nil { installationPending = false }
        checking = installationPending
        if !installationPending { lease = nil }
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        installationPending = false; checking = false; lease = nil
    }
}

struct WorkshopUpdatesView: View {
    @ObservedObject var updates: WorkshopUpdates
    let arabic: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(arabic ? "عِدّة جديدة للفواعلي" : "Fresh tools for Sudo Interns").font(.headline)
            Text((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " · " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")).font(.caption).foregroundStyle(.secondary)
            Text(arabic ? "التحديثات موقّعة، وباختيارك. الشغل لازم يخلص قبل بدء التحديث، والمهام الجديدة بتستنى لحد ما تقفل نافذته أو تعيد تشغيل الفواعلي." : "Updates are signed and started by you. Finish work before checking; new work waits until you dismiss the update or restart Sudo Interns.").font(.caption).foregroundStyle(.secondary)
            Button(arabic ? "افحص التحديثات" : "Check for updates") { updates.check(arabic: arabic) }.disabled(updates.checking)
            if updates.installationPending { Text(arabic ? "التحديث جاهز. أعد تشغيل الفواعلي لإكماله." : "An update is ready. Restart Sudo Interns to finish.").font(.caption) }
            if updates.unreachable { Text(arabic ? "ما قدرناش نعرف لو فيه نسخة أحدث. هنجرّب تاني لوحدنا، أو نزّل آخر نسخة من الموقع." : "We could not find out whether there is a newer version. We will try again, or get the latest one from the website.").font(.caption).foregroundStyle(Workshop.warning).fixedSize(horizontal: false, vertical: true) }
            if let message = updates.message { Text(message).font(.caption).textSelection(.enabled) }
            Link(arabic ? "موقع الفواعلي والتنزيل" : "Sudo Interns website & download", destination: URL(string: "https://daxow.com/fawaly")!)
        }
    }
}
