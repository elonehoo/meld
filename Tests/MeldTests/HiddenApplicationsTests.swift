@testable import Meld
import XCTest
import MeldCore

@MainActor private final class SampleApp: TabApplication {
    var isTerminated = false
    var isHidden = false
    var accepts = true
    var hides = 0
    var unhides = 0

    func hide() -> Bool { hides += 1; return accepts }
    func unhide() -> Bool { unhides += 1; return accepts }
}

final class HiddenApplicationsTests: XCTestCase {
    @MainActor func testWeChatTabSurvivesSlowRestoreWithQQStillVisible() async {
        let app = SampleApp(), tracker = HiddenApplications()
        let state = GroupState(groups: [WindowGroup(windows: ["WeChat", "QQ"])])
        _ = tracker.hide(app, tabs: ["WeChat"], now: 0)
        app.isHidden = true
        _ = tracker.reconcile(onScreen: ["QQ"], now: 0.1)
        tracker.restore(["WeChat"], now: 0.2)
        let late = tracker.reconcile(onScreen: ["QQ"], now: 2.5)
        XCTAssertTrue(late.arrived.isEmpty, "Only a window that appeared can be reported as restored")
        let candidates: Set<String> = tracker.isRestoring("WeChat") ? ["QQ", "WeChat"] : ["QQ"]
        let hidden = tracker.ids.union(tracker.waitingForPeer(now: 2.5))
        let visible = TabVisibility.available(in: state, onScreen: candidates, hidden: hidden)
        XCTAssertEqual(state.project(in: Display.example.usable, visible: visible).first?.windows, ["WeChat", "QQ"])
        XCTAssertTrue(TabVisibility.available(in: state, onScreen: ["WeChat"], hidden: hidden).isEmpty)
        XCTAssertGreaterThan(app.unhides, 1, "Retry the missing app while it is still hidden")
        app.isHidden = false
        let completion = tracker.reconcile(onScreen: ["QQ", "WeChat"], now: 2.6)
        XCTAssertEqual(completion.arrived, ["WeChat"])
        XCTAssertTrue(completion.external.isEmpty)
    }

    @MainActor func testReturningBeforeHideAcknowledgementDoesNotLoseTheTab() async {
        let app = SampleApp(), tracker = HiddenApplications()
        _ = tracker.hide(app, tabs: ["WeChat"], now: 0)
        tracker.restore(["WeChat"], now: 0.02)
        XCTAssertTrue(tracker.reconcile(onScreen: ["WeChat", "QQ"], now: 0.03).arrived.isEmpty)
        XCTAssertTrue(tracker.needsFollowUp(now: 0.05))
        XCTAssertTrue(tracker.reconcile(onScreen: ["WeChat", "QQ"], now: 0.23).arrived.isEmpty)
        app.isHidden = true
        _ = tracker.reconcile(onScreen: ["QQ"], now: 0.3)
        XCTAssertTrue(tracker.isRestoring("WeChat") || tracker.ids.contains("WeChat"))
        XCTAssertEqual(app.unhides, 2)
        app.isHidden = false
        XCTAssertEqual(tracker.reconcile(onScreen: ["WeChat", "QQ"], now: 0.4).arrived, ["WeChat"])
        XCTAssertFalse(tracker.needsFollowUp(now: 0.45))
    }

    @MainActor func testMissingWindowDuringTransitionsAndRealClosure() async {
        let app = SampleApp(), tracker = HiddenApplications()
        _ = tracker.hide(app, tabs: ["a"], now: 0)
        XCTAssertTrue(tracker.retainMissing("a", now: 0.1))
        XCTAssertFalse(tracker.retainMissing("other", now: 0.1))
        app.isHidden = true
        _ = tracker.reconcile(onScreen: [], now: 0.2)
        XCTAssertTrue(tracker.retainMissing("a", now: 20))
        tracker.restore(["a"], now: 21)
        app.isHidden = false
        XCTAssertTrue(tracker.retainMissing("a", now: 21.3))
        XCTAssertTrue(tracker.reconcile(onScreen: [], now: 21.3, present: ["a"]).arrived.isEmpty)
        XCTAssertFalse(tracker.retainMissing("a", now: 24))
        XCTAssertTrue(tracker.reconcile(onScreen: [], now: 24, present: []).arrived.isEmpty)
        XCTAssertFalse(tracker.hasPendingRestores)
    }

    @MainActor func testBoundedRetriesAndExplicitReselection() async {
        let app = SampleApp(), tracker = HiddenApplications()
        _ = tracker.hide(app, tabs: ["a"], now: 0)
        app.isHidden = true
        tracker.restore(["a"], now: 1)
        for tick in 1...100 {
            let result = tracker.reconcile(onScreen: [], now: 1 + Double(tick) / 10)
            XCTAssertTrue(result.arrived.isEmpty)
        }
        XCTAssertEqual(app.unhides, 4)
        XCTAssertTrue(tracker.retainMissing("a", now: 11))
        XCTAssertFalse(tracker.needsFollowUp(now: 11))
        tracker.restore(["a"], now: 12, retryPending: true)
        XCTAssertEqual(app.unhides, 5)
        app.isTerminated = true
        XCTAssertFalse(tracker.retainMissing("a", now: 12.1))
        XCTAssertTrue(tracker.reconcile(onScreen: ["a"], now: 12.1).arrived.isEmpty)
        XCTAssertFalse(tracker.hasPendingRestores)
    }

    @MainActor func testUserMinimizingOneWindowDuringRestoreIsRespected() async {
        let app = SampleApp(), tracker = HiddenApplications()
        _ = tracker.hide(app, tabs: ["a", "b"], now: 0)
        app.isHidden = true
        tracker.restore(["a"], now: 1)
        app.isHidden = false
        let result = tracker.reconcile(onScreen: ["b"], now: 1.1, present: ["a", "b"], minimized: ["a"])
        XCTAssertEqual(result.arrived, ["b"])
        XCTAssertFalse(tracker.hasPendingRestores)
        tracker.restore(["a"], now: 2, retryPending: true)
        XCTAssertEqual(app.unhides, 1)
    }

    func testIndependentWindowOrIncompleteInventoryPreventsHiding() {
        XCTAssertTrue(BackgroundWindows.coversApplication(requested: 1, total: 1, nativeTabs: [], titles: [""]))
        XCTAssertTrue(BackgroundWindows.coversApplication(requested: 2, total: 2, nativeTabs: [], titles: ["A", "B"]))
        XCTAssertFalse(BackgroundWindows.coversApplication(requested: 1, total: 2, nativeTabs: [], titles: ["A", "B"]))
        XCTAssertFalse(BackgroundWindows.coversApplication(requested: 1, total: 0, nativeTabs: [], titles: []))
        XCTAssertFalse(BackgroundWindows.coversApplication(requested: 0, total: 0, nativeTabs: [], titles: []))
    }

    func testOnlyAnExactNativeTabGroupCanAccountForExtraWindows() {
        let tabs = ["A", "B", "C", "D", "E", "F"]
        func eligible(_ names: [String], native: [String]) -> Bool {
            BackgroundWindows.coversApplication(requested: 1, total: names.count, nativeTabs: native, titles: names)
        }
        XCTAssertTrue(eligible(tabs.reversed(), native: tabs))
        XCTAssertFalse(eligible(tabs + ["Other"], native: tabs))
        XCTAssertFalse(eligible(["A", "B"], native: ["A", "C"]))
        XCTAssertFalse(eligible(["A", "A"], native: ["A", "A"]))
        XCTAssertFalse(eligible(["A", ""], native: ["A", ""]))
    }

    @MainActor func testOneRequestForAllBackgroundWindowsAndOneRestore() async {
        let app = SampleApp(), tracker = HiddenApplications()
        XCTAssertTrue(tracker.hide(app, tabs: ["a", "b"], now: 1))
        XCTAssertFalse(tracker.hide(app, tabs: ["a", "b"], now: 1.1))
        XCTAssertTrue(tracker.reconcile(onScreen: ["a", "b"], now: 1.2).external.isEmpty)
        app.isHidden = true
        _ = tracker.reconcile(onScreen: [], now: 1.3)
        XCTAssertEqual(tracker.ids, ["a", "b"])
        tracker.restore(["b"], now: 1.4)
        tracker.restore(["a"], now: 1.5)
        XCTAssertTrue(tracker.ids.isEmpty)
        XCTAssertTrue(tracker.isRestoring("a"))
        XCTAssertTrue(tracker.isRestoring("b"))
        app.isHidden = false
        let result = tracker.reconcile(onScreen: ["a", "b"], now: 1.6)
        XCTAssertEqual(result.arrived, ["a", "b"])
        XCTAssertTrue(result.external.isEmpty)
        XCTAssertEqual(app.hides, 1)
        XCTAssertEqual(app.unhides, 1)
    }

    @MainActor func testQuickSwitchAndRestorationOutsideMeld() async {
        let app = SampleApp(), tracker = HiddenApplications()
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 1))
        app.isHidden = true
        tracker.restore(["a"], now: 1.1)
        app.isHidden = false
        XCTAssertFalse(tracker.hide(app, tabs: ["a"], now: 1.2))
        XCTAssertEqual(tracker.reconcile(onScreen: ["a"], now: 1.3).arrived, ["a"])
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 1.4))
        app.isHidden = true
        _ = tracker.reconcile(onScreen: [], now: 1.5)
        app.isHidden = false
        XCTAssertEqual(tracker.reconcile(onScreen: ["a"], now: 1.6).external, ["a"])
        XCTAssertTrue(tracker.ids.isEmpty)
        tracker.restore(["a"], now: 1.7)
        XCTAssertEqual(app.unhides, 1)
    }

    @MainActor func testUnacknowledgedHideWaitsForOriginalDeadline() async {
        let app = SampleApp(), tracker = HiddenApplications()
        _ = tracker.hide(app, tabs: ["a"], now: 1)
        tracker.restore(["a"], now: 1.1)
        XCTAssertTrue(tracker.reconcile(onScreen: ["a"], now: 1.3).arrived.isEmpty)
        XCTAssertTrue(tracker.isRestoring("a"))
        XCTAssertEqual(tracker.reconcile(onScreen: ["a"], now: 3.01).arrived, ["a"])
        XCTAssertFalse(tracker.isRestoring("a"))
    }

    @MainActor func testUserHiddenTerminatedAndUnresponsiveAppsAreNeverClaimedPermanently() async {
        let app = SampleApp(), tracker = HiddenApplications()
        app.isHidden = true
        XCTAssertFalse(tracker.hide(app, tabs: ["a"], now: 1))
        tracker.restore(["a"], now: 1.1)
        XCTAssertEqual(app.hides + app.unhides, 0)
        app.isHidden = false
        app.accepts = false
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 2))
        _ = tracker.reconcile(onScreen: ["a"], now: 4.5)
        XCTAssertTrue(tracker.ids.isEmpty)
        app.accepts = true
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 5))
        XCTAssertTrue(tracker.reconcile(onScreen: ["a"], now: 8).external.isEmpty)
        XCTAssertTrue(tracker.ids.isEmpty)
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 9))
        app.isTerminated = true
        tracker.restore(["a"], now: 10)
        XCTAssertTrue(tracker.ids.isEmpty)
        XCTAssertEqual(app.unhides, 0)
    }

    @MainActor func testDelayedHideDespiteNegativeReplyAndStaleUnhide() async {
        let app = SampleApp(), tracker = HiddenApplications()
        app.accepts = false
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 1))
        app.isHidden = true
        _ = tracker.reconcile(onScreen: [], now: 1.1)
        app.isHidden = false
        _ = tracker.reconcile(onScreen: [], now: 3.5)
        XCTAssertEqual(tracker.ids, ["a"])
        XCTAssertEqual(tracker.reconcile(onScreen: ["a"], now: 3.6).external, ["a"])
    }

    @MainActor func testDelayedUnhideIsStillMeldsSelection() async {
        let app = SampleApp(), tracker = HiddenApplications()
        app.accepts = false
        XCTAssertTrue(tracker.hide(app, tabs: ["a"], now: 1))
        app.isHidden = true
        _ = tracker.reconcile(onScreen: [], now: 1.1)
        tracker.restore(["a"], now: 1.2)
        XCTAssertTrue(tracker.isRestoring("a"))
        XCTAssertTrue(tracker.ids.isEmpty)
        app.isHidden = false
        let update = tracker.reconcile(onScreen: ["a"], now: 1.3)
        XCTAssertEqual(update.arrived, ["a"])
        XCTAssertTrue(update.external.isEmpty)
    }
}
