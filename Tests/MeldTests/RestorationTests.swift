import CoreGraphics
import Foundation
@testable import Meld
import MeldCore
import XCTest

final class RestorationTests: XCTestCase {
    private let frame = CGRect(x: 40, y: 50, width: 700, height: 520)

    private func window(_ pid: pid_t, _ number: UInt32, _ app: String, _ title: String) -> ManagedWindow {
        ManagedWindow(id: "\(pid):\(number)", pid: pid, bundleID: "test.\(app)", appName: app,
                      title: title, frame: frame, minimized: false, onScreen: true)
    }

    private func saved(_ items: [ManagedWindow]) throws -> Desktop {
        var desk = Desktop()
        let id = try XCTUnwrap(desk.state.merge(items.map(\.id), frame: frame, in: Display.example.usable))
        desk.state.editGroup(id) {
            $0.pair = [items[0].id, items[1].id]
            $0.split = 0.42
            $0.active = items[1].id
        }
        desk.remember(items)
        return desk
    }

    func testDelayedRelaunchAfterEmptyFirstScanPreservesLayoutAndUpdatesSavedIDs() throws {
        let original = try saved([window(10, 1, "Editor", "A"), window(20, 2, "Browser", "B")])
        let encoded = try JSONEncoder().encode(original)
        var desk = try JSONDecoder().decode(Desktop.self, from: encoded)
        let editor = window(30, 3, "Editor", "New document")
        let browser = window(40, 4, "Browser", "New page")
        XCTAssertTrue(desk.reconnect([]).isEmpty)
        XCTAssertEqual(desk, original)
        XCTAssertEqual(desk.reconnect([browser]), ["20:2": browser.id])
        desk.remember([browser])
        XCTAssertEqual(desk.reconnect([browser, editor]), ["10:1": editor.id])
        var expected = original.state
        expected.reconnect(["10:1": editor.id, "20:2": browser.id])
        XCTAssertEqual(desk.state, expected)
        XCTAssertEqual(desk.references, [editor.id: Reference(editor), browser.id: Reference(browser)])
        let savedAgain = try JSONEncoder().encode(desk)
        XCTAssertFalse(String(decoding: savedAgain, as: UTF8.self).contains("New document"))
        XCTAssertEqual(try JSONDecoder().decode(Desktop.self, from: savedAgain), desk)
    }

    func testMultipleDocumentsReconnectByTitleWithoutGuessing() throws {
        let a = window(10, 1, "Editor", "A"), b = window(10, 2, "Editor", "B")
        var desk = try saved([a, b])
        let b2 = window(20, 3, "Editor", "B"), a2 = window(20, 4, "Editor", "A")
        XCTAssertTrue(desk.reconnect([window(20, 5, "Editor", "Unrelated")]).isEmpty)
        XCTAssertEqual(desk.reconnect([b2, a2]), [a.id: a2.id, b.id: b2.id])
        XCTAssertEqual(desk.state.ids, [a2.id, b2.id])
        XCTAssertEqual(desk.state.groups.first?.active, b2.id)
    }

    func testVisibleCompanionDistinguishesOtherwiseIdenticalGroups() throws {
        let old = window(10, 1, "Editor", "A"), anchor = window(20, 2, "Browser", "B")
        let other = window(11, 3, "Editor", "A"), hidden = window(21, 4, "Terminal", "C")
        var desk = try saved([other, hidden])
        desk.state.merge([old.id, anchor.id])
        desk.remember([old, anchor])
        let fresh = window(30, 5, "Editor", "A")
        XCTAssertTrue(desk.reconnect([fresh]).isEmpty)
        XCTAssertEqual(desk.reconnect([fresh, anchor]), [old.id: fresh.id])
        XCTAssertEqual(desk.state.ids, [other.id, hidden.id, fresh.id, anchor.id])
    }

    func testLegacyTemporaryIDMigratesEvenIfTheTitleChanged() throws {
        let a = window(10, 1, "Editor", "A"), b = window(20, 2, "Browser", "B")
        var desk = try saved([a, b])
        let temporary = "10:\(UUID().uuidString)"
        desk.state.reconnect([a.id: temporary])
        desk.references[temporary] = desk.references.removeValue(forKey: a.id)
        let fresh = window(10, 1, "Editor", "Edited")
        XCTAssertEqual(desk.reconnect([fresh, b]), [temporary: fresh.id])
        XCTAssertEqual(desk.references[fresh.id], Reference(fresh))
    }

    func testSkipAmbiguousAlreadyGroupedAndSimultaneouslyVisibleWindows() throws {
        let old = window(10, 1, "Editor", "A"), peer = window(10, 2, "Editor", "A")
        let anchor = window(20, 3, "Browser", "B")
        var desk = try saved([old, anchor])
        let snapshots = [old.id: WindowSnapshot(window: old, samePIDPeers: [peer.id])]
        XCTAssertTrue(desk.reconnect([peer, anchor], snapshots: snapshots).isEmpty)
        let a = window(30, 4, "Editor", "A"), b = window(30, 5, "Editor", "A")
        XCTAssertTrue(desk.reconnect([anchor, a, b], snapshots: snapshots).isEmpty)
        XCTAssertTrue(desk.reconnect([anchor, a], managed: [a.id]).isEmpty)
        XCTAssertEqual(desk.state.ids, [old.id, anchor.id])
    }

    func testHiddenAndOtherSpaceWindowsKeepTheirSlots() throws {
        let a = window(10, 1, "Editor", "A"), b = window(20, 2, "Browser", "B")
        let peer = window(10, 3, "Editor", "A")
        var desk = try saved([a, b])
        let snapshots = [a.id: WindowSnapshot(window: a)]
        XCTAssertTrue(desk.reconnect([peer], snapshots: snapshots).isEmpty)
        XCTAssertTrue(desk.reconnect([peer, b], currentIDs: [a.id, b.id, peer.id], snapshots: snapshots).isEmpty)
        XCTAssertTrue(desk.reconnect([peer], currentIDs: [b.id, peer.id], snapshots: snapshots).isEmpty)
        XCTAssertEqual(desk.state.ids, [a.id, b.id])
    }

    func testDissolvedGroupDoesNotReturn() throws {
        let a = window(10, 1, "Editor", "A"), b = window(20, 2, "Browser", "B")
        var desk = try saved([a, b])
        desk.state.remove(a.id)
        desk.remember([b])
        XCTAssertTrue(desk.reconnect([window(30, 3, "Editor", "A"), b]).isEmpty)
        XCTAssertTrue(desk.references.isEmpty)
        XCTAssertTrue(desk.state.groups.isEmpty)
    }

    func testReturningWeChatWindowWithNewNumberKeepsItsTabBesideQQ() throws {
        let wechat = window(10, 1, "WeChat", "Chats"), qq = window(20, 2, "QQ", "QQ")
        var desk = try saved([wechat, qq])
        let updated = window(10, 3, "WeChat", "Another chat")
        let snapshots = [wechat.id: WindowSnapshot(window: wechat)]
        XCTAssertEqual(desk.reconnect([qq, updated], snapshots: snapshots), [wechat.id: updated.id])
        XCTAssertEqual(desk.state.groups.first?.windows, [updated.id, qq.id])
        XCTAssertEqual(desk.state.groups.first?.active, qq.id)
    }
}
