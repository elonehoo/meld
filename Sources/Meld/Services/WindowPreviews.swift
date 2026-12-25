import AppKit
import Observation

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
              !store.stopped, WindowCapture.allowed,
              let plan = store.arrangement.plans[store.selected] else {
            clear()
            return
        }
        guard task == nil else { return }
        let targets = plan.active.compactMap { store.captureTarget($0) }
        guard !targets.isEmpty else { clear(); return }
        task = Task { [weak self] in
            var updated: [String: CGImage] = [:]
            for await (id, image) in WindowCapture.thumbnails(of: targets, longest: 800) { updated[id] = image }
            if !Task.isCancelled {
                self?.images = updated
                self?.task = nil
            }
        }
    }
}

extension MeldStore {
    func captureTarget(_ id: String) -> WindowCapture.Target? {
        guard let pid = window(id)?.pid, let number = access.number(for: id) else { return nil }
        return WindowCapture.Target(id: id, pid: pid, number: number)
    }

    func setPreviews(_ value: Bool) {
        guard !value || requestCapture(for: "预览") else { return }
        var new = options
        new.previews = value
        updateOptions(new)
        previews.update(self)
    }

    func setPictures(_ value: Bool) {
        guard !value || requestCapture(for: "拖动画面") else { return }
        var new = options
        new.pictures = value
        updateOptions(new)
    }

    private func requestCapture(for feature: String) -> Bool {
        if WindowCapture.allowed || CGRequestScreenCaptureAccess() { return true }
        toast("允许屏幕录制后，请重新打开 Meld 并开启\(feature)")
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }
}
