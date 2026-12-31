import XCTest

/// Runs in a clean simulator. The input is a copy of the public default JSON.
final class DocumentPickerTests: XCTestCase {
    private func evidence(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testSelectingLocalJSON() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-WujiePresets", "-WujiePickerCheck"]
        app.launch()
        let open = app.buttons["从文件导入"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:30))
        open.tap()
        // The document provider is a remote UI. While it is loading, the
        // accessibility tree can still contain hidden app views behind it.
        // The test fixture sets the initial directory, so wait for the file
        // cell itself, never an app title or a duplicate folder name.
        let candidate = app.cells.matching(
            NSPredicate(format:"identifier CONTAINS[c] %@ OR label CONTAINS[c] %@", "WujieSample", "WujieSample")
        ).firstMatch
        let found = candidate.waitForExistence(timeout:60)
        evidence("picker")
        XCTAssertTrue(found)
        XCTAssertTrue(candidate.isEnabled)
        XCTAssertTrue(candidate.isHittable)
        candidate.tap()
        let done = app.buttons["立即使用"].firstMatch
        let success = done.waitForExistence(timeout:30)
        evidence("import")
        XCTAssertTrue(success)
        done.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS '导入' AND label CONTAINS '空白身份'")).firstMatch.waitForExistence(timeout:15))
    }
}
