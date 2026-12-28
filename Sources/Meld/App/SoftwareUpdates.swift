import AppKit
import Observation
import Sparkle

@MainActor @Observable
final class SoftwareUpdates: NSObject, @MainActor SPUStandardUserDriverDelegate {
    @ObservationIgnored private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self
    )
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var onReminderChange: ((String?) -> Void)?

    private(set) var canCheck = false
    private(set) var automaticallyChecks = false
    private(set) var availableVersion: String? {
        didSet { onReminderChange?(availableVersion) }
    }

    nonisolated static func isEnabled(in info: [String: Any]) -> Bool {
        guard info["MeldUpdatesDisabled"] as? Bool != true,
              let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
              url.scheme == "https", url.host?.isEmpty == false,
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32 else { return false }
        return true
    }

    static func startIfConfigured() -> SoftwareUpdates? {
        guard isEnabled(in: Bundle.main.infoDictionary ?? [:]) else { return nil }
        return SoftwareUpdates()
    }

    private override init() {
        super.init()
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated { self?.canCheck = change.newValue ?? false }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated { self?.automaticallyChecks = change.newValue ?? false }
            }
        ]
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    var actionTitle: String {
        availableVersion.map { "查看 Meld \($0) 更新…" } ?? "检查更新…"
    }

    func check() {
        guard controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    // Sparkle validates its native menu item even if a check starts while the menu is open.
    func makeMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: actionTitle, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                              keyEquivalent: "")
        item.target = controller
        item.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        return item
    }

    // A scheduled check should never take focus from an app in the user's window group.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                             andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        if !handleShowingUpdate { availableVersion = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
