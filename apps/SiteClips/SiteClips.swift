// Short clips for jmapconnect.app and the one minute video (Paul, 20 Dec 2026): the website shows a feature moving,
// not just a still. Each test does one thing slowly, the way a person would, while .github/workflows/site-shots.yml
// records the iPhone simulator's screen. Sample mail only (-JCDemo -JCSite), so the clips never show real email.
// These are not checks: they never run before a TestFlight upload.

import XCTest

#if os(iOS)

final class SiteClips: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ screen: String, _ extra: [String] = []) {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-JCDemo", "-JCSite", "-JCScreen", screen] + extra
        app.launch()
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    private var rows: XCUIElementQuery { app.cells.containing(NSPredicate(format: "identifier == 'email-row'")) }
    private func text(_ s: String) -> XCUIElement { app.staticTexts[s].firstMatch }
    private func button(_ s: String) -> XCUIElement { app.buttons[s].firstMatch }

    /// Types like a person, a word at a time.
    private func type(_ words: String, into element: XCUIElement) {
        for word in words.split(separator: " ", omittingEmptySubsequences: false) {
            element.typeText(String(word) + " ")
            pause(0.12)
        }
    }

    /// Scrolls the inbox until an email whose row mentions these words shows.
    private func row(_ words: String) -> XCUIElement {
        let r = rows.containing(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        for _ in 0..<6 where !(r.exists && r.isHittable) { app.swipeUp(velocity: .slow); pause(0.6) }
        return r
    }

    // MARK: Website clips

    /// Settings, Appearance: tap through every colour theme, then back to Blue.
    func testColourThemes() {
        launch("appearance", ["-JCPane", "appearance"])
        XCTAssertTrue(button("Teal").waitForExistence(timeout: 30))
        pause(2)
        for name in ["Indigo", "Teal", "Green", "Orange", "Rose", "Purple", "Graphite", "Blue"] {
            button(name).tap()
            pause(1.4)
        }
        pause(1)
    }

    /// Settings, Appearance: drag Travel above Clients in the folder order.
    func testDragToReorder() {
        launch("appearance", ["-JCPane", "appearance"])
        let travel = text("Travel")
        XCTAssertTrue(button("Teal").waitForExistence(timeout: 30))
        pause(1.5)
        for _ in 0..<6 where !travel.isHittable { app.swipeUp(velocity: .slow) }
        pause(1.5)
        let clients = text("Clients")
        XCTAssertTrue(clients.exists)
        travel.press(forDuration: 1.0, thenDragTo: clients, withVelocity: .slow, thenHoldForDuration: 0.6)
        pause(2)
    }

    /// The inbox: swipe an email to show its buttons, then archive it.
    func testSwipeToArchive() {
        launch("inbox")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        let r = rows.element(boundBy: 3)
        let start = r.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: r.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(1.6)
        let archive = button("Archive")
        if archive.waitForExistence(timeout: 3) { archive.tap() }
        pause(2.5)
    }

    /// A sign in code email: Copy code.
    func testCopyCode() {
        launch("code")
        let copy = button("Copy code")
        XCTAssertTrue(copy.waitForExistence(timeout: 30))
        pause(2.5)
        copy.tap()
        pause(2.5)
    }

    /// Open a conversation from the inbox: the row shows who's in it and how many emails.
    func testOpenConversation() {
        launch("inbox")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        let lisbon = row("Lisbon")
        pause(1.5)
        lisbon.tap()
        pause(3)
        app.swipeUp(velocity: .slow)
        pause(2)
    }

    /// An email in German: Translate.
    func testTranslate() {
        launch("translate")
        let t = button("Translate")
        XCTAssertTrue(t.waitForExistence(timeout: 30))
        pause(2.5)
        t.tap()
        pause(5)
    }

    // MARK: Video scenes (the one minute video on the home page)

    /// Scroll the inbox, then open an email and read it.
    func testVideoInbox() {
        launch("inbox")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        app.swipeUp(velocity: 400); pause(1.2)
        app.swipeDown(velocity: 400); pause(1.2)
        text("Sketches for the spring launch").tap(); pause(3)
        app.swipeUp(velocity: 300); pause(1.5)
        app.swipeDown(velocity: 500); pause(1.5)
    }

    /// A new email, typed out.
    func testVideoWrite() {
        launch("inbox")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        let new = button("New message")
        guard new.waitForExistence(timeout: 5) else { return }
        new.tap(); pause(1.2)
        let to = app.textFields.element(boundBy: 0)
        if to.waitForExistence(timeout: 4) { to.tap(); type("maya@studio-north.example", into: to) }
        pause(0.4)
        let subject = app.textFields.element(boundBy: 1)
        if subject.exists { subject.tap(); type("Lunch on Friday?", into: subject) }
        pause(0.4)
        let body = app.textViews.firstMatch
        if body.exists {
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.02)).tap(); pause(0.4)
            type("Hi Maya, are you free for lunch on Friday? My treat.", into: body)
        }
        pause(2.5)
    }

    /// Search the whole mailbox.
    func testVideoSearch() {
        launch("inbox")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(1.5)
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 3) { app.swipeDown(velocity: 300) }
        guard field.waitForExistence(timeout: 3) else { return }
        field.tap(); pause(0.6)
        type("Lisbon", into: field)
        pause(2.5)
        app.keyboards.buttons["search"].tap()
        pause(2.5)
    }

    /// Masked Email: make a new address for a sign up form.
    func testVideoMasked() {
        launch("masked")
        let new = button("New masked address")
        guard new.waitForExistence(timeout: 30) else { return }
        pause(2)
        new.tap(); pause(1.2)
        let note = app.textFields.firstMatch
        if note.waitForExistence(timeout: 4) { note.tap(); type("Garden centre", into: note) }
        pause(0.8)
        let make = button("Make and copy")
        if make.exists { make.tap() }
        pause(3)
    }

    /// Dark mode (the workflow switches the simulator to dark first).
    func testVideoDark() {
        launch("inbox")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30))
        pause(2)
        text("Sketches for the spring launch").tap(); pause(3)
        app.swipeUp(velocity: 300); pause(2)
    }
}
#endif
