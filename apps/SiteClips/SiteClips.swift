// Short clips for jmapconnect.app (Paul, 20 Dec 2026): the website shows a feature moving, not just a still.
// Each test does one thing slowly, the way a person would, while .github/workflows/site-shots.yml records the
// iPhone simulator's screen. Sample mail only (-JCDemo -JCSite), so the clips never show real email.
// These are not checks: they never run before a TestFlight upload.

import XCTest

#if os(iOS)

final class SiteClips: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ screen: String, _ extra: [String] = []) {
        continueAfterFailure = true
        app = XCUIApplication()
        // -themeIcon NO: no "you have changed the icon" alert in the middle of the colour clip.
        app.launchArguments = ["-JCDemo", "-JCSite", "-JCScreen", screen, "-themeIcon", "NO"] + extra
        app.launch()
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    /// Settings, Appearance: tap through every colour theme, then back to Blue.
    func testColourThemes() {
        launch("appearance", ["-JCPane", "appearance"])
        XCTAssertTrue(app.buttons["Teal"].waitForExistence(timeout: 30))
        pause(2)
        for name in ["Indigo", "Teal", "Green", "Orange", "Rose", "Purple", "Graphite", "Blue"] {
            app.buttons[name].firstMatch.tap()
            pause(1.4)
        }
        pause(1)
    }

    /// Settings, Appearance: drag Travel above Clients in the folder order.
    func testDragToReorder() {
        launch("appearance", ["-JCPane", "appearance"])
        let travel = app.staticTexts["Travel"].firstMatch
        XCTAssertTrue(app.buttons["Teal"].waitForExistence(timeout: 30))
        pause(1.5)
        for _ in 0..<6 where !travel.isHittable { app.swipeUp(velocity: .slow) }
        pause(1.5)
        let clients = app.staticTexts["Clients"].firstMatch
        XCTAssertTrue(clients.exists)
        travel.press(forDuration: 1.0, thenDragTo: clients, withVelocity: .slow, thenHoldForDuration: 0.6)
        pause(2)
    }

    /// The inbox: swipe an email away to archive it.
    func testSwipeToArchive() {
        launch("inbox")
        let rows = app.cells.containing(NSPredicate(format: "identifier == 'email-row'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        let row = rows.element(boundBy: 2)
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 1.0)
        pause(1.5)
        start.press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: -0.4, dy: 0.5)), withVelocity: .default, thenHoldForDuration: 0)
        pause(2)
    }

    /// A sign in code email: Copy code.
    func testCopyCode() {
        launch("code")
        let copy = app.buttons["Copy code"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 30))
        pause(2.5)
        copy.tap()
        pause(2.5)
    }

    /// Open a conversation from the inbox: the row shows who's in it and how many emails.
    func testOpenConversation() {
        launch("inbox")
        let rows = app.cells.containing(NSPredicate(format: "identifier == 'email-row'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        rows.containing(NSPredicate(format: "label CONTAINS 'Lisbon'")).firstMatch.tap()
        pause(2.5)
        app.swipeUp(velocity: .slow)
        pause(2)
    }
}
#endif
