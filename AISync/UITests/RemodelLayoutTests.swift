import XCTest

@MainActor
final class RemodelLayoutTests: XCTestCase {
    func testMinimumWindowKeepsConflictChoicesAndApplyVisible() {
        let app = launchReview(width: 820, height: 650)
        app.staticTexts["CLAUDE.md"].firstMatch.click()
        reveal(app.buttons["resolve-defer"], in: app)
        for identifier in ["resolve-local", "resolve-remote", "resolve-edit", "resolve-defer", "apply-changes"] {
            XCTAssertTrue(app.buttons[identifier].isHittable, identifier)
        }
        capture(app, name: "remodel-minimum-conflict")
        app.buttons["resolve-local"].click()
        reveal(app.buttons["resolve-defer"], in: app)
        XCTAssertTrue(app.buttons["resolve-defer"].isHittable)
        XCTAssertTrue(app.buttons["apply-changes"].isHittable)
        app.buttons["resolve-edit"].click()
        XCTAssertTrue(app.textViews["resolution-editor"].waitForExistence(timeout: 5))
        app.buttons["use-edited-contents"].click()
        reveal(app.staticTexts["edited-resolution-preview"], in: app)
        XCTAssertTrue(app.staticTexts["edited-resolution-preview"].exists)
        reveal(app.buttons["resolve-defer"], in: app)
        XCTAssertTrue(app.buttons["resolve-defer"].isHittable)
        XCTAssertTrue(app.buttons["apply-changes"].isHittable)
        capture(app, name: "remodel-minimum-edited")
    }

    func testSettingsSaveStaysVisibleWithoutScrolling() {
        let app = launchReview(width: 820, height: 650)
        app.staticTexts["Settings"].firstMatch.click()
        XCTAssertTrue(app.textFields["Codex root"].isHittable)
        XCTAssertTrue(app.buttons["Save local settings"].isHittable)
        capture(app, name: "remodel-minimum-settings")
    }

    func testDefaultWindowComparisonLayout() {
        let app = launchReview(width: 1100, height: 760)
        XCTAssertTrue(app.staticTexts["Review changes"].isHittable)
        XCTAssertTrue(app.buttons["apply-changes"].isHittable)
        capture(app, name: "remodel-desktop")
    }

    func testDarkWindowConflictLayout() {
        let app = launchReview(width: 1100, height: 760, dark: true)
        app.staticTexts["CLAUDE.md"].firstMatch.click()
        XCTAssertTrue(app.buttons["resolve-local"].isHittable)
        capture(app, name: "remodel-dark")
    }

    func testRecoveryActionsStayTogetherAtBothWindowSizes() {
        let app = launchRecovery()
        let window = app.windows.firstMatch
        resize(window, width: 1100, height: 760)
        let defaultWidth = window.frame.width
        let defaultGap = assertRecoveryLayout(in: app)
        capture(app, name: "recovery-default")

        resize(window, width: 820, height: 650)
        XCTAssertLessThan(window.frame.width, defaultWidth - 100)
        let compactGap = assertRecoveryLayout(in: app)
        XCTAssertEqual(compactGap, defaultGap, accuracy: 8)
        capture(app, name: "recovery-compact")
    }

    func testCancellingEitherRecoverySheetReturnsToPendingRecovery() {
        let app = launchRecovery()
        let resume = app.buttons["Review and resume recovery"]
        let restore = app.buttons["Restore local backup…"]
        for (action, confirmation) in [
            (resume, "confirm-apply"),
            (restore, "Restore local files")
        ] {
            action.click()
            let sheet = app.sheets.firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 5))
            let confirm = sheet.buttons[confirmation]
            XCTAssertTrue(confirm.exists)
            XCTAssertFalse(confirm.isEnabled)
            sheet.buttons["Cancel"].click()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
            XCTAssertTrue(resume.isHittable)
            XCTAssertTrue(restore.isHittable)
            XCTAssertFalse(app.buttons["check-changes"].isEnabled)
        }
    }

    func testReviewedConflictAndDeletionKeepApplyConfirmation() {
        let app = launchReview(width: 1100, height: 760)
        app.staticTexts["CLAUDE.md"].firstMatch.click()
        app.buttons["resolve-local"].click()
        app.staticTexts["Skills"].firstMatch.click()
        app.staticTexts["obsolete"].firstMatch.click()
        app.staticTexts["SKILL.md"].firstMatch.click()
        reveal(app.buttons["resolve-delete"], in: app)
        app.buttons["resolve-delete"].click()
        XCTAssertTrue(app.buttons["apply-changes"].isEnabled)
        app.buttons["apply-changes"].click()
        let confirm = app.buttons["confirm-apply"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        capture(app, name: "remodel-apply-confirmation")
        app.checkBoxes["confirm-private-review"].click()
        app.checkBoxes["confirm-idle"].click()
        confirm.click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Verified '")).firstMatch.waitForExistence(timeout: 8))
    }

    func testRepositoryVisibilityAndCreationRemainExplicit() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.activate()
        XCTAssertTrue(app.buttons["sign-in"].waitForExistence(timeout: 8))
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.buttons["copy-and-open-github"].waitForExistence(timeout: 5))
        app.buttons["copy-and-open-github"].click()
        XCTAssertTrue(app.buttons["inspect-repository"].waitForExistence(timeout: 5))
        app.buttons["inspect-repository"].click()
        let visibility = app.descendants(matching: .any).matching(identifier: "repository-visibility").firstMatch
        XCTAssertTrue(visibility.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["create-repository"].isEnabled)
        visibility.descendants(matching: .any).matching(NSPredicate(format: "label == 'Private'")).firstMatch.click()
        XCTAssertFalse(app.buttons["create-repository"].isEnabled)
        app.checkBoxes["confirm-create"].click()
        XCTAssertTrue(app.buttons["create-repository"].isEnabled)
        capture(app, name: "remodel-repository-confirmation")
    }

    private func launchReview(width: CGFloat, height: CGFloat, dark: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--fixture-review", "-ApplePersistenceIgnoreState", "YES"] + (dark ? ["--fixture-dark"] : [])
        app.launch()
        app.activate()
        XCTAssertTrue(app.staticTexts["AGENTS.md"].firstMatch.waitForExistence(timeout: 8))
        resize(app.windows.firstMatch, width: width, height: height)
        return app
    }

    private func launchRecovery() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--fixture-recovery", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
        XCTAssertTrue(app.buttons["Review and resume recovery"].waitForExistence(timeout: 8))
        return app
    }

    private func assertRecoveryLayout(in app: XCUIApplication) -> CGFloat {
        let status = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Remote state")).firstMatch
        let help = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Existing backups")).firstMatch
        let resume = app.buttons["Review and resume recovery"]
        let restore = app.buttons["Restore local backup…"]
        XCTAssertTrue(status.isHittable)
        XCTAssertTrue(help.isHittable)
        XCTAssertTrue(resume.isHittable)
        XCTAssertTrue(restore.isHittable)

        let resumeFrame = resume.frame
        let restoreFrame = restore.frame
        XCTAssertLessThanOrEqual(status.frame.maxY, min(resumeFrame.minY, restoreFrame.minY))
        XCTAssertLessThanOrEqual(max(resumeFrame.maxY, restoreFrame.maxY), help.frame.minY)
        XCTAssertFalse(resumeFrame.intersects(restoreFrame))
        let gap = abs(resumeFrame.midY - restoreFrame.midY) <= 4
            ? restoreFrame.minX - resumeFrame.maxX
            : restoreFrame.minY - resumeFrame.maxY
        XCTAssertGreaterThanOrEqual(gap, 0)
        XCTAssertLessThanOrEqual(gap, 32)

        let check = app.buttons["check-changes"]
        XCTAssertTrue(check.exists)
        XCTAssertFalse(check.isEnabled)
        XCTAssertFalse(app.buttons["apply-changes"].exists)
        XCTAssertFalse(app.staticTexts["Scan coverage"].exists)
        return gap
    }

    private func resize(_ window: XCUIElement, width: CGFloat, height: CGFloat) {
        for _ in 0..<3 {
            let origin = window.coordinate(withNormalizedOffset: .zero)
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -2, dy: -2))
            corner.click(forDuration: 0.2, thenDragTo: origin.withOffset(CGVector(dx: width - 2, dy: height - 2)))
            if window.frame.width <= width + 12, window.frame.height <= height + 20 { break }
        }
        XCTAssertLessThanOrEqual(window.frame.width, width + 12)
        XCTAssertLessThanOrEqual(window.frame.height, height + 20)
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !element.isHittable {
            app.scrollViews["change-review-scroll"].firstMatch.scroll(byDeltaX: 0, deltaY: -350)
        }
    }
}
