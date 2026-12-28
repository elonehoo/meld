import XCTest
@testable import Meld

final class SoftwareUpdatesTests: XCTestCase {
    private func releaseInfo() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testReleaseChecksGitHubButRequiresConfirmationToInstall() throws {
        let info = try releaseInfo()
        XCTAssertTrue(SoftwareUpdates.isEnabled(in: info))
        XCTAssertEqual(info["SUFeedURL"] as? String, "https://github.com/elonehoo/meld/releases/latest/download/appcast.xml")
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUAutomaticallyUpdate"] as? Bool, false)
        XCTAssertEqual(info["SUAllowsAutomaticUpdates"] as? Bool, false)
        XCTAssertEqual(info["SUVerifyUpdateBeforeExtraction"] as? Bool, true)
        XCTAssertEqual(info["SURequireSignedFeed"] as? Bool, true)
        XCTAssertEqual(info["SURequireFeedBundleIdentifier"] as? Bool, true)
    }

    func testDevelopmentAndUnconfiguredBuildsNeverStartUpdater() throws {
        var info = try releaseInfo()
        info["MeldUpdatesDisabled"] = true
        XCTAssertFalse(SoftwareUpdates.isEnabled(in: info))
        XCTAssertFalse(SoftwareUpdates.isEnabled(in: [:]))
        info["MeldUpdatesDisabled"] = nil
        info["SUFeedURL"] = "http://example.com/appcast.xml"
        XCTAssertFalse(SoftwareUpdates.isEnabled(in: info))
        info["SUFeedURL"] = "https://example.com/appcast.xml"
        info["SUPublicEDKey"] = "truncated"
        XCTAssertFalse(SoftwareUpdates.isEnabled(in: info))
    }
}
