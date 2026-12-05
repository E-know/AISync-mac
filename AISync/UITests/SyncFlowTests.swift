import XCTest

final class SyncFlowTests: XCTestCase {
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + arguments
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        return app
    }
    @MainActor
    func testRepositoryInspectionShowsProgressAndReenablesControls() {
        let app = launch(["--fixture-slow-inspect"])
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.buttons["copy-and-open-github"].waitForExistence(timeout: 5))
        app.buttons["copy-and-open-github"].click()
        let inspect = app.buttons["inspect-repository"]
        XCTAssertTrue(inspect.waitForExistence(timeout: 5))

        inspect.click()

        let progress = app.staticTexts["repository-inspection-status"]
        guard progress.waitForExistence(timeout: 2) else { XCTFail("Repository inspection must show its loading status"); return }
        XCTAssertFalse(inspect.isEnabled)
        XCTAssertFalse(app.textFields["repository-name"].isEnabled)
        XCTAssertFalse(app.buttons["create-repository"].exists)
        let loading = XCTAttachment(screenshot: app.screenshot())
        loading.name = "repository-inspection"
        loading.lifetime = .keepAlways
        add(loading)

        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: inspect)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 8), .completed)
        XCTAssertFalse(progress.exists)
        XCTAssertTrue(app.buttons["create-repository"].exists)
    }
    func testCheckingForChangesShowsProgressAndReturnsToReview() {
        let app = launch(["--fixture-review", "--fixture-slow-check"])
        let check = app.buttons["check-changes"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["AGENTS.md"].firstMatch.waitForExistence(timeout: 5))

        check.click()

        let progress = app.staticTexts["checking-changes-title"]
        XCTAssertTrue(progress.waitForExistence(timeout: 2))
        XCTAssertFalse(check.isEnabled)
        XCTAssertFalse(app.buttons["apply-changes"].isEnabled)
        XCTAssertFalse(app.staticTexts["AGENTS.md"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Scan coverage"].exists)
        let loading = XCTAttachment(screenshot: app.screenshot())
        loading.name = "checking-for-changes"
        loading.lifetime = .keepAlways
        add(loading)

        let fileProgress = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'instructions/'"), object: app.staticTexts["checking-changes-detail"])
        XCTAssertEqual(XCTWaiter.wait(for: [fileProgress], timeout: 20), .completed)

        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: check)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 40), .completed)
        XCTAssertFalse(progress.exists)
        XCTAssertTrue(app.staticTexts["AGENTS.md"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Scan coverage"].exists)
        let result = XCTAttachment(screenshot: app.screenshot())
        result.name = "comparison-complete"
        result.lifetime = .keepAlways
        add(result)
    }
    func testSignedOutAndPublicPrivateCreationRequiresConfirmation() {
        let app = launch()
        XCTAssertTrue(app.buttons["sign-in"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["fixture-label"].exists)
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.buttons["copy-and-open-github"].waitForExistence(timeout: 5))
        app.buttons["copy-and-open-github"].click()
        XCTAssertTrue(app.buttons["inspect-repository"].waitForExistence(timeout: 5))
        app.buttons["inspect-repository"].click()
        XCTAssertTrue(app.segmentedControls["repository-visibility"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls["repository-visibility"].buttons["Public"].isSelected)
        XCTAssertFalse(app.buttons["create-repository"].isEnabled)
        app.segmentedControls["repository-visibility"].buttons["Private"].click()
        XCTAssertTrue(app.segmentedControls["repository-visibility"].buttons["Private"].isSelected)
        app.checkBoxes["confirm-create"].click()
        app.buttons["create-repository"].click()
        XCTAssertTrue(app.checkBoxes["confirm-initialize"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["initialize-repository"].isEnabled)
    }
    func testCollisionSuggestionMustBeInspectedAndConfirmed() {
        let app = launch(["--fixture-collision"])
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.buttons["copy-and-open-github"].waitForExistence(timeout: 5))
        app.buttons["copy-and-open-github"].click()
        XCTAssertTrue(app.buttons["inspect-repository"].waitForExistence(timeout: 5))
        app.buttons["inspect-repository"].click()
        XCTAssertTrue(app.buttons["use-suggested-name"].waitForExistence(timeout: 5))
        app.buttons["use-suggested-name"].click()
        XCTAssertEqual(app.textFields["repository-name"].stringValue, "SyncMyAgentRules-2")
        XCTAssertFalse(app.buttons["create-repository"].exists)
        app.buttons["inspect-repository"].click()
        XCTAssertTrue(app.buttons["create-repository"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["create-repository"].isEnabled)
    }
    func testNativeAuthenticationSheetCanCancelAndReportDenial() {
        let app = launch(["--fixture-auth-denied"])
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.staticTexts["authorization-code"].waitForExistence(timeout: 5))
        app.buttons["cancel-github-login"].click()
        XCTAssertTrue(app.buttons["sign-in"].isEnabled)
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.buttons["copy-and-open-github"].waitForExistence(timeout: 5))
        app.buttons["copy-and-open-github"].click()
        XCTAssertTrue(app.staticTexts["authentication-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["retry-github-login"].exists)
        app.buttons["retry-github-login"].click()
        XCTAssertTrue(app.staticTexts["authorization-code"].waitForExistence(timeout: 5))
        app.buttons["cancel-github-login"].click()
        XCTAssertTrue(app.buttons["sign-in"].isEnabled)
    }
    func testPendingAuthenticationCanCancelAfterOpeningGitHub() {
        let app = launch(["--fixture-auth-pending"])
        app.buttons["sign-in"].click()
        XCTAssertTrue(app.staticTexts["authorization-code"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["inspect-repository"].exists)
        app.buttons["copy-and-open-github"].click()
        XCTAssertTrue(app.staticTexts["authorization-copy-status"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["github-approval-status"].exists)
        XCTAssertFalse(app.buttons["inspect-repository"].exists)
        app.buttons["cancel-github-login"].click()
        XCTAssertTrue(app.buttons["sign-in"].isEnabled)
        XCTAssertFalse(app.staticTexts["authorization-code"].exists)
    }
    @MainActor
    func testConflictChoicesShowReadyToApplyAndDeferredStates() {
        continueAfterFailure = false
        let app = launch(["--fixture-review"])
        XCTAssertTrue(app.staticTexts["CLAUDE.md"].firstMatch.waitForExistence(timeout: 5))
        app.staticTexts["CLAUDE.md"].firstMatch.click()
        let status = app.staticTexts["change-review-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.stringValue, "Needs resolution")
        XCTAssertTrue(app.staticTexts["Run focused tests."].exists)
        XCTAssertTrue(app.staticTexts["Run the full test suite."].exists)
        app.buttons["resolve-local"].click()
        XCTAssertEqual(status.stringValue, "Ready to apply")
        XCTAssertTrue(app.staticTexts["conflict-resolution-summary"].stringValue.contains("Use this Mac"))

        app.buttons["resolve-remote"].click()
        XCTAssertEqual(status.stringValue, "Ready to apply")
        XCTAssertTrue(app.staticTexts["conflict-resolution-summary"].stringValue.contains("Use GitHub"))

        app.buttons["resolve-defer"].click()
        XCTAssertEqual(status.stringValue, "Deferred")
    }
    @MainActor
    func testConflictEditorRequiresConfirmationAndPreviewsChosenContents() {
        continueAfterFailure = false
        let app = launch(["--fixture-review"])
        XCTAssertTrue(app.staticTexts["CLAUDE.md"].firstMatch.waitForExistence(timeout: 5))
        app.staticTexts["CLAUDE.md"].firstMatch.click()
        let status = app.staticTexts["change-review-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.stringValue, "Needs resolution")
        let editedContents = "# Project guidance\nRun focused tests.\n"

        app.buttons["resolve-edit"].click()
        let editor = app.textViews["resolution-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.stringValue, editedContents)
        app.buttons["Cancel"].click()
        XCTAssertEqual(status.stringValue, "Needs resolution")

        app.buttons["resolve-edit"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.stringValue, editedContents)
        app.buttons["use-edited-contents"].click()

        XCTAssertEqual(status.stringValue, "Ready to apply")
        XCTAssertTrue(app.staticTexts["conflict-resolution-summary"].stringValue.contains("Use edited contents"))
        let preview = app.staticTexts["edited-resolution-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.stringValue, editedContents)
        app.buttons["resolve-edit"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.stringValue, editedContents)
        app.buttons["Cancel"].click()
        XCTAssertEqual(status.stringValue, "Ready to apply")
        XCTAssertEqual(preview.stringValue, editedContents)
    }
    func testChangeReviewRequiresConflictAndDeletionChoices() {
        let app = launch(["--fixture-review"])
        XCTAssertTrue(app.staticTexts["AGENTS.md"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["apply-changes"].isEnabled)
        app.staticTexts["CLAUDE.md"].firstMatch.click()
        XCTAssertTrue(app.buttons["resolve-local"].waitForExistence(timeout: 5))
        app.buttons["resolve-local"].click()
        XCTAssertFalse(app.buttons["apply-changes"].isEnabled)
        app.staticTexts["obsolete/SKILL.md"].firstMatch.click()
        app.buttons["resolve-delete"].click()
        XCTAssertTrue(app.buttons["apply-changes"].isEnabled)
        app.buttons["apply-changes"].click()
        XCTAssertTrue(app.buttons["confirm-apply"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["confirm-apply"].isEnabled)
        app.checkBoxes["confirm-private-review"].click()
        app.checkBoxes["confirm-idle"].click()
        app.buttons["confirm-apply"].click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Verified '")).firstMatch.waitForExistence(timeout: 8))
    }
}

private extension XCUIElement {
    var stringValue: String { value as? String ?? "" }
}
