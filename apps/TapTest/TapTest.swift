// The tap test: the things every person does in their first minute, done the way a person does them, with taps.
// Runs on an iPhone simulator before every TestFlight upload (.github/workflows/testflight.yml, job "taptest").
// If any of it fails, nothing is uploaded. Added 6 Dec 2026 after 1.2 shipped with emails that wouldn't open on tap.

import XCTest

final class TapTest: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // Sample mail, starting on the inbox with nothing open.
        app.launchArguments = ["-JCDemo", "-JCScreen", "inbox"]
        app.launch()
    }

    /// One per email: the list's cells that hold an email row (the identifier is on the row's content).
    private var rows: XCUIElementQuery { app.cells.containing(NSPredicate(format: "identifier == 'email-row'")) }
    private var openTitle: XCUIElement { app.descendants(matching: .any).matching(identifier: "open-email-title").firstMatch }

    private func waitForInbox() {
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30), "The inbox never showed any emails")
    }

    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 5), "No way back to the inbox")
        back.tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), "Going back didn't return to the inbox")
    }

    /// Tapping an email opens it, and tapping another after going back opens that one too.
    func testTappingAnEmailOpensIt() {
        waitForInbox()
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(openTitle.waitForExistence(timeout: 10), "Tapping the first email didn't open it")
        goBack()
        XCTAssertTrue(rows.count > 1, "The sample inbox should have more than one email")
        rows.element(boundBy: 1).tap()
        XCTAssertTrue(openTitle.waitForExistence(timeout: 10), "Tapping the second email didn't open it")
        XCTAssertTrue(app.buttons["Reply"].firstMatch.waitForExistence(timeout: 5), "The open email has no Reply button")
    }

    /// While selecting, a tap ticks the email instead of opening it; after Done, a tap opens it again.
    func testSelectTicksThenTapOpensAgain() {
        waitForInbox()
        let select = app.buttons["select-button"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 5), "No Select button")
        select.tap()
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(app.images["Selected"].firstMatch.waitForExistence(timeout: 5), "Tapping while selecting didn't tick the email")
        XCTAssertFalse(openTitle.exists, "Tapping while selecting opened the email")
        select.tap()
        rows.element(boundBy: 0).tap()
        XCTAssertTrue(openTitle.waitForExistence(timeout: 10), "After Done, tapping an email didn't open it")
    }
}
