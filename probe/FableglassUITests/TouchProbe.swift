import XCTest

/// Temporary. Opens About with real touches and tries to scroll and tap it.
@MainActor
final class TouchProbe: XCTestCase {
    func testAbout() async throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-movesScenery", "<false/>", "-iconFollowsWorld", "<false/>"]
        app.launch()
        func button(_ l: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label ==[c] %@", l)).firstMatch }
        func say(_ s: String) { print("TOUCH \(s)") }
        if button("Begin").waitForExistence(timeout: 8) { button("Begin").tap() }
        _ = button("Settings").waitForExistence(timeout: 10); sleep(1)
        button("Settings").tap(); sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "About Fableglass")).firstMatch
        say("about row exists \(row.exists)")
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap(); sleep(2)
        func state(_ when: String) {
            for t in ["The name", "Privacy", "Your card", "Dark"] {
                let e = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", t)).firstMatch
                say("\(when): \(t) exists \(e.exists) frame \(e.exists ? "\(e.frame)" : "-") hittable \(e.exists && e.isHittable)")
            }
            say("\(when): close exists \(button("Close").exists) hittable \(button("Close").exists && button("Close").isHittable)")
        }
        state("opened")
        app.swipeUp(); sleep(1); state("after one swipe")
        app.swipeUp(); sleep(1); state("after two swipes")
        if button("Close").exists { button("Close").tap(); sleep(2); say("closed: \(!button("Close").exists)") }
        for i in 0..<3 { if row.isHittable { row.tap(); sleep(1); let ok = button("Close").exists; if ok { button("Close").tap() }; sleep(1); say("again \(i): opened \(ok) closed \(!button("Close").exists)") } }
    }
}
