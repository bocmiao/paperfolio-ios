import XCTest

final class PaperfolioWorkflowTests: XCTestCase {
    @MainActor private func launch(samples: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["FLATLY_UI_TESTING"] = "1"
        if samples { app.launchEnvironment["FLATLY_DEMO_DATA"] = "1" }
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testHomeAndBackup() {
        let app = launch(samples: false)
        XCTAssertTrue(app.buttons["library.scanButton"].waitForExistence(timeout: 15))
        capture(app, name: "01-纸序首页")
        let backup = app.buttons["备份与恢复"].firstMatch
        XCTAssertTrue(backup.waitForExistence(timeout: 8))
        backup.tap()
        XCTAssertTrue(app.buttons["创建完整备份"].waitForExistence(timeout: 8))
        capture(app, name: "02-备份恢复")
    }

    @MainActor func testImportedLibraryOpensDeliveryOfficeAndStudio() {
        let app = launch(samples: true)
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ["library.recentCard", "library.documentCard"]))
        let card = cards.firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 45))
        capture(app, name: "03-资料库")
        card.tap()
        for (key, name) in [("delivery", "04-材料交付"), ("office", "05-文字表格"), ("studio", "06-页面工具")] {
            let button = app.buttons["workspace." + key].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 12))
            button.tap()
            XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10))
            capture(app, name: name)
            let back = app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 10))
            back.tap()
        }
    }
}
