import Foundation
import MeldCore
import XCTest

final class CommandTests: XCTestCase {
    func testSimpleCommands() throws {
        let routes: [String: MeldCommand] = [
            "open": .open, "everything": .everything, "zoom-in": .zoomIn, "zoom-out": .zoomOut,
            "back": .back, "forward": .forward, "frame-window": .frameWindow,
            "frame-desktop": .frameDesktop, "toggle-desktop": .toggleDesktop,
            "split-finder": .splitFinder, "arrange": .arrange, "float-all": .floatAll,
            "float": .float, "next-tab": .nextTab, "previous-tab": .previousTab,
            "settings": .settings(nil),
        ]
        for (action, command) in routes {
            let url = try XCTUnwrap(URL(string: "meld://\(action)"))
            XCTAssertEqual(MeldCommand(url: url), command, url.absoluteString)
        }
    }

    func testViews() throws {
        for n in 1...9 {
            let save = try XCTUnwrap(URL(string: "meld://save-view?n=\(n)"))
            let restore = try XCTUnwrap(URL(string: "meld://view?n=\(n)"))
            XCTAssertEqual(MeldCommand(url: save), .saveView(n))
            XCTAssertEqual(MeldCommand(url: restore), .view(n))
        }
    }

    func testDirectionsAndSettings() throws {
        for edge in DockEdge.allCases {
            let url = try XCTUnwrap(URL(string: "meld://dock?edge=\(edge.rawValue)"))
            XCTAssertEqual(MeldCommand(url: url), .dock(edge))
        }
        let directions: [String: DockEdge] = ["up": .top, "down": .bottom, "left": .left, "right": .right]
        for (direction, edge) in directions {
            let url = try XCTUnwrap(URL(string: "meld://neighbour?dir=\(direction)"))
            XCTAssertEqual(MeldCommand(url: url), .neighbour(edge))
        }
        let settings = try XCTUnwrap(URL(string: "MELD://Settings/?pane=Shortcuts"))
        XCTAssertEqual(MeldCommand(url: settings), .settings("shortcuts"))
    }

    func testMalformedCommandsAreIgnored() throws {
        for raw in [
            "https://arrange", "meld:arrange", "meld:///arrange", "meld://invalid",
            "meld://arrange/other", "meld://example@arrange", "meld://arrange:123", "meld://arrange#foo",
            "meld://view", "meld://save-view?n=", "meld://view?n=0", "meld://view?n=10",
            "meld://view?n=-1", "meld://view?n=01", "meld://save-view?n=1&n=2", "meld://view?slot=1",
            "meld://arrange?other=1", "meld://neighbour?dir=center", "meld://neighbour?dir=diagonal",
            "meld://dock?edge=up", "meld://dock", "meld://settings?pane=..%2Fpath",
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertNil(MeldCommand(url: url), raw)
        }
    }
}
