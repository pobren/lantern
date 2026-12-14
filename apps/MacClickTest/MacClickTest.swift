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

    /// A different email from the first: on the Mac both the list cell and the row inside it can carry the
    /// identifier, so the next match may be the same email again. The next email is the first one lower down.
    private func secondRow() -> XCUIElement {
        let first = rows.element(boundBy: 0).frame
        for i in 1..<min(rows.count, 12) {
            let r = rows.element(boundBy: i)
            if r.frame.minY >= first.maxY - 2 { return r }
        }
        XCTFail("The sample inbox should have more than one email")
        return rows.element(boundBy: 1)
    }

    /// Toolbar buttons on the Mac can report "not hittable" while they are plainly on screen: click their middle.
    private func press(_ e: XCUIElement) {
        e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    /// Prints what the test can see, for the Actions log when something fails.
    private func dump(_ why: String) {
        print("MACCLICK \(why): rows \(rows.count), title '\(openTitle.exists ? titleText() : "-")'")
        for i in 0..<min(rows.count, 6) { let r = rows.element(boundBy: i); print("MACCLICK row \(i) \(r.elementType.rawValue) \(r.frame) \(r.label.prefix(60))") }
        for line in app.debugDescription.split(separator: "\n") where line.contains("email-row") || line.contains("Selected") || line.contains("select-button") || line.contains("open-email-title") || line.contains("Done") {
            print("MACCLICK ui \(line.prefix(220))")
        }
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
        dump("after first click")

        secondRow().click()
        let changed = expectation(for: NSPredicate { _, _ in self.openTitle.exists && self.titleText() != first }, evaluatedWith: nil)
        if XCTWaiter.wait(for: [changed], timeout: 10) != .completed { dump("second click"); XCTFail("Clicking a second email didn't open it") }
        XCTAssertTrue(app.buttons["Reply"].firstMatch.waitForExistence(timeout: 5), "The open email has no Reply button")
    }

    /// While selecting, a click ticks the email (once, not ticked then unticked) and doesn't open it.
    func testSelectTicksOnce() {
        waitForInbox()
        let select = app.buttons["select-button"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 5), "No Select button")
        press(select)
        sleep(1)
        dump("after Select")
        rows.element(boundBy: 0).click()
        sleep(1)
        dump("after click while selecting")
        XCTAssertTrue(app.images["Selected"].firstMatch.waitForExistence(timeout: 5), "Clicking while selecting didn't tick the email")
        sleep(1)
        XCTAssertTrue(app.images["Selected"].firstMatch.exists, "The tick came off again straight away")
        XCTAssertFalse(openTitle.exists, "Clicking while selecting opened the email")
    }
}
