// The Mac click test: opens the sample mail on the Mac and clicks emails the way a person does.
// Added 14 Dec 2026 after Matt (community) found that on Mac 1.3, on macOS 26.7, clicking an email never opened it:
// the reading pane kept saying "No conversation selected". The iPhone tap test (TapTest) couldn't see that.
// Runs before every TestFlight upload that includes the Mac (.github/workflows/taptest.yml, job "macclick").

import XCTest

final class MacClickTest: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // Sample mail, starting on the inbox with nothing open.
        app.launchArguments = ["-JCDemo", "-JCScreen", "inbox", "-NSQuitAlwaysKeepsWindows", "NO"]
        app.launch()
        app.activate()
    }

    private var rows: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "email-row") }
    private var openTitle: XCUIElement { app.descendants(matching: .any).matching(identifier: "open-email-title").firstMatch }

    private func waitForInbox() {
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30), "The inbox never showed any emails")
        // The window settles to its size first.
        sleep(2)
    }

    private func titleText() -> String {
        (openTitle.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? openTitle.label
    }

    /// Clicking an email opens it in the reading pane, and clicking another opens that one instead.
    func testClickingAnEmailOpensIt() {
        waitForInbox()
        XCTAssertFalse(openTitle.exists, "An email was already open before anything was clicked")
        XCTAssertTrue(app.staticTexts["No conversation selected"].exists, "The reading pane should start empty")

        rows.element(boundBy: 0).click()
        XCTAssertTrue(openTitle.waitForExistence(timeout: 10), "Clicking the first email didn't open it")
        let first = titleText()

        XCTAssertTrue(rows.count > 1, "The sample inbox should have more than one email")
        rows.element(boundBy: 1).click()
        let changed = expectation(for: NSPredicate { _, _ in self.openTitle.exists && self.titleText() != first }, evaluatedWith: nil)
        wait(for: [changed], timeout: 10)
        XCTAssertTrue(app.buttons["Reply"].firstMatch.waitForExistence(timeout: 5), "The open email has no Reply button")
    }

    /// While selecting, a click ticks the email (once, not ticked then unticked) and doesn't open it.
    func testSelectTicksOnce() {
        waitForInbox()
        let select = app.buttons["select-button"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 5), "No Select button")
        select.click()
        rows.element(boundBy: 0).click()
        XCTAssertTrue(app.images["Selected"].firstMatch.waitForExistence(timeout: 5), "Clicking while selecting didn't tick the email")
        sleep(1)
        XCTAssertTrue(app.images["Selected"].firstMatch.exists, "The tick came off again straight away")
        XCTAssertFalse(openTitle.exists, "Clicking while selecting opened the email")
    }
}
