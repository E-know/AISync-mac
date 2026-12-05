import XCTest

@MainActor
final class WindowLayoutTests: XCTestCase {
    func testConnectedEmptyChangesUseTheWindowHeight() {
        let app = launchReview()
        app.staticTexts["Settings"].firstMatch.click()
        let save = app.buttons["Save local settings"]
        for _ in 0..<6 where !save.isHittable {
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -700)
        }
        XCTAssertTrue(save.isHittable)
        save.click()
        app.staticTexts["Changes"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["Ready when you are"].waitForExistence(timeout: 5))

        assertChangesFillWindow(app)
        capture(app, name: "connected-empty-changes-layout")
    }

    func testReviewChangesUseTheWindowHeight() {
        let app = launchReview()

        assertChangesFillWindow(app)
        XCTAssertTrue(app.staticTexts["Scan coverage"].exists)
        capture(app, name: "review-changes-layout")
    }

    func testClearingChangeSelectionKeepsReviewPanesFullSize() {
        let app = launchReview()
        let window = app.windows.firstMatch
        for compact in [false, true] {
            if compact {
                let origin = window.coordinate(withNormalizedOffset: .zero)
                let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
                corner.click(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: 818, dy: 648)))
                XCTAssertLessThanOrEqual(window.frame.width, 832)
                XCTAssertLessThanOrEqual(window.frame.height, 670)
            }
            let selectAll = app.buttons["select-all-changes"]
            let listOrigin = selectAll.frame.origin
            let review = app.scrollViews["change-review-scroll"]
            XCTAssertTrue(review.exists)
            let reviewFrame = review.frame
            let blank = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: selectAll.frame.midX - window.frame.minX,
                dy: reviewFrame.maxY - 16 - window.frame.minY
            ))

            blank.click()

            XCTAssertTrue(app.staticTexts["Select a change"].waitForExistence(timeout: 5))
            capture(app, name: compact ? "review-selection-cleared-minimum" : "review-selection-cleared-wide")
            XCTAssertEqual(selectAll.frame.minX, listOrigin.x, accuracy: 2)
            XCTAssertEqual(selectAll.frame.minY, listOrigin.y, accuracy: 2)
            assertChangesFillWindow(app)

            app.staticTexts["AGENTS.md"].firstMatch.click()
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            XCTAssertEqual(review.frame.width, reviewFrame.width, accuracy: 2)
            XCTAssertEqual(review.frame.height, reviewFrame.height, accuracy: 2)
        }
    }

    private func launchReview() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--fixture-review", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["AGENTS.md"].firstMatch.waitForExistence(timeout: 5))
        let window = app.windows.firstMatch
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: 300, dy: 220)))
        return app
    }

    private func assertChangesFillWindow(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.staticTexts["Review changes"]
        let apply = app.buttons["apply-changes"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertLessThan(title.frame.minY - app.windows.firstMatch.frame.minY, 160, file: file, line: line)
        XCTAssertLessThan(app.windows.firstMatch.frame.maxY - apply.frame.maxY, 70, file: file, line: line)
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
