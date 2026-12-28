import AppKit
import MeldCore
import XCTest
@testable import Meld

final class WithdrawnWindowTests: XCTestCase {
    private let frame = CGRect(x: 171, y: 78, width: 1313, height: 979)
    private let bundle = "com.tencent.xinWeChat"

    private func row(pid: pid_t = 766, number: CGWindowID = 157, layer: Int = 0) -> [String: Any] {
        [kCGWindowOwnerPID as String: NSNumber(value: pid),
         kCGWindowNumber as String: NSNumber(value: number),
         kCGWindowLayer as String: layer,
         kCGWindowBounds as String: frame.dictionaryRepresentation]
    }

    private func weChat(minimized: Bool = false) -> ManagedWindow {
        ManagedWindow(id: "766:157", pid: 766, bundleID: bundle, appName: "微信",
                      title: "Chat", frame: frame, minimized: minimized, onScreen: !minimized)
    }

    @MainActor func testQQForegroundEmptyWeChatWindowListAndReturn() throws {
        let suite = "com.elonehoo.Meld.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        let wx = weChat()
        let qq = ManagedWindow(id: "808:103", pid: 808, bundleID: "com.tencent.qq", appName: "QQ",
                               title: "", frame: frame, minimized: false, onScreen: true)
        store.options.singleWindowInMissionControl = true
        store.displays = [.example]
        store.windows = [wx, qq]
        var desk = Desktop()
        desk.state.merge([wx.id, qq.id])
        desk.remember(store.windows)
        store.desktop = desk
        let saved = desk.references
        let ids = [wx.id, qq.id]
        let group = try XCTUnwrap(desk.state.groups.first?.id)

        // Recorded sequence: QQ on screen, WeChat reports no AXWindows
        // but WindowServer still lists its original off-screen window.
        for _ in 0..<8 {
            let member = try XCTUnwrap(store.groupedWindowIdentities().first { $0.id == wx.id })
            let tab = try XCTUnwrap(member.withdrawnWindow(appName: wx.appName, bundle: bundle, row: row(),
                                                          primaryHeight: 2160))
            store.windows = [qq, tab]
            XCTAssertTrue(tab.withdrawn)
            XCTAssertFalse(tab.onScreen)
            let visible = store.available(on: .example)
            TabVisibility.keepVisiblePane(in: &desk.state, withdrawn: store.withdrawnIDs, visible: visible)
            let plan = Plan(state: desk.state, bounds: frame, visible: Set(visible.map(\.id)))
            XCTAssertEqual(plan.projected.first?.windows, ids)
            XCTAssertEqual(plan.projected.first?.active, qq.id)
            XCTAssertEqual(plan.projected.first?.id, group)
            desk.remember(store.windows)
            XCTAssertEqual(desk.references, saved)
            store.windows = [tab]
            XCTAssertTrue(store.available(on: .example).isEmpty, "No ghost group on another Space")
        }
        store.windows = [wx, qq]
        XCTAssertTrue(store.withdrawnIDs.isEmpty)
        XCTAssertTrue(desk.reconnect(store.windows).isEmpty)
        XCTAssertEqual(desk.state.ids, ids)
        XCTAssertEqual(store.managed, ids)
    }

    func testClosedReplacedMinimizedAndUnrelatedWindowsDoNotSupplyATab() throws {
        let member = try XCTUnwrap(GroupWindowIdentity(id: "766:157", bundleID: bundle))
        for candidate in [nil, row(pid: 808), row(number: 158), row(layer: 3)] {
            XCTAssertNil(member.withdrawnWindow(appName: "微信", bundle: bundle, row: candidate, primaryHeight: 2160))
        }
        XCTAssertNil(member.withdrawnWindow(appName: "QQ", bundle: "com.tencent.qq", row: row(), primaryHeight: 2160))
        let minimized = try XCTUnwrap(GroupWindowIdentity(id: member.id, bundleID: bundle,
                                                         previous: weChat(minimized: true)))
        XCTAssertNil(minimized.withdrawnWindow(appName: "微信", bundle: bundle, row: row(), primaryHeight: 2160))
        XCTAssertNil(GroupWindowIdentity(id: "766:temporary", bundleID: bundle))
        XCTAssertNil(GroupWindowIdentity(id: "766:0", bundleID: bundle))
    }

    func testOneClickUnhidesThenReopensWithdrawnWeChatAndSelectsItWhenVisible() throws {
        let wx = weChat()
        let qq = "808:103"
        let state = GroupState(groups: [WindowGroup(windows: [wx.id, qq], active: qq)])
        let group = try XCTUnwrap(state.groupID(for: wx.id))
        let member = try XCTUnwrap(GroupWindowIdentity(id: wx.id, bundleID: bundle, previous: wx))
        var request = PendingTabSelection(display: "display", group: group, id: wx.id, activate: true, started: 10)
        let hidden = ManagedWindow(id: wx.id, pid: wx.pid, bundleID: bundle, appName: wx.appName, title: "",
                                   frame: frame, minimized: false, onScreen: false)
        XCTAssertEqual(request.advance(in: state, window: hidden, restoring: true, now: 10), .wait)
        XCTAssertEqual(request.advance(in: state, window: wx, restoring: true, now: 10.02), .wait)
        // The same window was absent from optionIncludingWindow and AXWindows
        // but still present in optionAll after unhide. Do not wait for click #2.
        var reads = 0
        var inventory = WindowInventory {
            reads += 1
            return [self.row(pid: 808, number: 103), self.row()]
        }
        XCTAssertNil(member.withdrawnWindow(appName: wx.appName, bundle: bundle, row: nil, primaryHeight: 2160))
        let tab = try XCTUnwrap(member.withdrawnWindow(appName: wx.appName, bundle: bundle,
                                                     inventory: &inventory, primaryHeight: 2160))
        XCTAssertEqual(request.advance(in: state, window: tab, restoring: false, now: 10.08), .reopen)
        for tick in 1...25 {
            XCTAssertEqual(request.advance(in: state, window: tab, restoring: false, now: 10 + Double(tick) / 10), .wait)
            let available = TabVisibility.available(in: state, onScreen: [qq], hidden: [tab.id])
            XCTAssertEqual(available, [wx.id, qq])
            XCTAssertNotNil(inventory.row(157))
        }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(request.advance(in: state, window: wx, restoring: false, now: 12.6), .select)
    }

    func testPendingSelectionCancelsOnMinimizeDetachAndTimeout() throws {
        let wx = weChat(), qq = "808:103"
        let state = GroupState(groups: [WindowGroup(windows: [wx.id, qq], active: qq)])
        let group = try XCTUnwrap(state.groupID(for: wx.id))
        var request = PendingTabSelection(display: "display", group: group, id: wx.id, activate: true, started: 10)
        XCTAssertEqual(request.advance(in: state, window: weChat(minimized: true), restoring: false, now: 11), .cancel)
        XCTAssertEqual(request.advance(in: GroupState(), window: wx, restoring: false, now: 11), .cancel)
        XCTAssertEqual(request.advance(in: state, window: wx, restoring: false, now: 16), .cancel)
    }

    @MainActor func testReturningWindowWinsWithoutWaitingForFocusAndConsumesSelectionOnce() throws {
        let wx = weChat(), qq = "808:103"
        let store = MeldStore()
        var desk = Desktop(state: GroupState(groups: [WindowGroup(windows: [wx.id, qq], active: qq)]))
        let group = try XCTUnwrap(desk.state.groupID(for: wx.id))
        store.pendingTab = PendingTabSelection(display: "display", group: group, id: wx.id, activate: true, started: 10)
        store.windows = []
        XCTAssertNil(store.completeTabSelection(on: "display", desk: &desk, now: 10.1))
        XCTAssertEqual(desk.state.group(id: group)?.active, qq)
        store.windows = [wx]
        XCTAssertEqual(store.completeTabSelection(on: "display", desk: &desk, now: 10.3), wx.id)
        XCTAssertEqual(desk.state.group(id: group)?.active, wx.id)
        XCTAssertNil(store.pendingTab)
        XCTAssertNil(store.completeTabSelection(on: "display", desk: &desk, now: 10.4))
    }
}
