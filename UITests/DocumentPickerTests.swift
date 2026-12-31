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
        XCTAssertTrue(open.waitForExistence(timeout:10))
        open.tap()
        let candidate = app.descendants(matching:.any).matching(
            NSPredicate(format:"label CONTAINS[c] %@", "WujieSample")
        ).firstMatch
        if !candidate.waitForExistence(timeout:6) {
            let browse = app.buttons.matching(NSPredicate(format:"label IN %@", ["Browse","浏览"])).firstMatch
            if browse.exists { browse.tap() }
            let local = app.descendants(matching:.any).matching(
                NSPredicate(format:"label CONTAINS[c] 'On My iPhone' OR label CONTAINS '我的 iPhone'")
            ).firstMatch
            if local.waitForExistence(timeout:2) { local.tap() }
            let folder = app.descendants(matching:.any).matching(
                NSPredicate(format:"label BEGINSWITH '无界' OR label BEGINSWITH 'Wujie,'")
            ).firstMatch
            if folder.waitForExistence(timeout:2) { folder.tap() }
        }
        let found = candidate.waitForExistence(timeout:5)
        evidence("picker")
        XCTAssertTrue(found)
        XCTAssertTrue(candidate.isEnabled)
        candidate.tap()
        let done = app.buttons["立即使用"].firstMatch
        let success = done.waitForExistence(timeout:10)
        evidence("import")
        XCTAssertTrue(success)
        done.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS '导入' AND label CONTAINS '空白身份'")).firstMatch.waitForExistence(timeout:5))
    }
}
