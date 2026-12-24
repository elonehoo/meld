import AppKit
import Observation
import ScreenCaptureKit

/// Still images are held only while the layout panel is active. Use the
/// verified owner + window number, never a whole-display capture or a title.
@MainActor @Observable
final class WindowPreviews {
    private(set) var images: [String: CGImage] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    func clear() {
        task?.cancel()
        task = nil
        if !images.isEmpty { images.removeAll() }
    }

    func update(_ store: MeldStore) {
        guard store.options.previews, store.authorized, store.controlVisible, store.page == .layout,
              !store.stopped, CGPreflightScreenCaptureAccess(),
              let plan = store.arrangement.plans[store.selected] else {
            clear()
            return
        }
        guard task == nil else { return }
        let targets = plan.active.compactMap { id -> (String, pid_t, CGWindowID)? in
            guard let pid = store.window(id)?.pid, let number = store.access.number(for: id) else { return nil }
            return (id, pid, number)
        }
        guard !targets.isEmpty else { clear(); return }
        task = Task { [weak self] in
            var updated: [String: CGImage] = [:]
            if let shareable = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) {
                for (key, pid, number) in targets {
                    if Task.isCancelled { return }
                    guard let window = shareable.windows.first(where: {
                        $0.windowID == number && $0.owningApplication?.processID == pid
                    }) else { continue }
                    let filter = SCContentFilter(desktopIndependentWindow: window)
                    let size = filter.contentRect.size
                    guard size.width > 0, size.height > 0 else { continue }
                    let scale = min(1, 800 / max(size.width, size.height))
                    let configuration = SCStreamConfiguration()
                    configuration.width = max(2, Int(size.width * scale))
                    configuration.height = max(2, Int(size.height * scale))
                    configuration.showsCursor = false
                    configuration.ignoreShadowsSingleWindow = true
                    configuration.capturesAudio = false
                    updated[key] = try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                               configuration: configuration)
                }
            }
            if !Task.isCancelled {
                self?.images = updated
                self?.task = nil
            }
        }
    }
}

extension MeldStore {
    func setPreviews(_ value: Bool) {
        var new = options
        if value && !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
            toast("允许屏幕录制后，请重新打开 Meld 并开启预览")
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        new.previews = value
        updateOptions(new)
        previews.update(self)
    }
}
