import UIKit
import WorldKit
import XCTest

/// Chooses worlds the way a person does, then goes to the Home Screen and looks at the icon.
///
/// The icon is recognised from its pixels, by finding which of the 22 drawings it is
/// closest to. Nothing the app says about itself is used as evidence.
///
/// Simulators with iOS 26.1 and later often refuse every icon change, so the full test
/// needs an earlier one. testNewestIOS accepts either outcome, but not a silent failure.
@MainActor
final class HomeScreenTests: XCTestCase {
    private let app = XCUIApplication()
    private let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() async throws {
        continueAfterFailure = true
        // Endless animations would keep the test waiting for the screen to settle.
        app.launchArguments = ["-movesScenery", "<false/>"]
    }

    // MARK: Steps

    private func start() {
        app.launch()
        let begin = button("Begin")
        if begin.waitForExistence(timeout: 6) { begin.tap() }
        XCTAssertTrue(button("Settings").waitForExistence(timeout: 10))
        dismissAlert(wait: 3)
        button("Settings").tap()
    }

    private func button(_ label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch }

    private func enter(_ id: WorldID) {
        let name = Worlds[id].name, enter = button("Enter \(name)")
        button("Explore all 22 worlds").tap()
        XCTAssertTrue(button(name).waitForExistence(timeout: 8), "The gallery opened")
        button(name).tap()
        if enter.waitForExistence(timeout: 8) {
            enter.tap()
        } else {
            // Already there, from an earlier test.
            let here = button("\(name), in use")
            XCTAssertTrue(here.exists, "\(name) came to the front")
            here.tap()
        }
        XCTAssertTrue(button("Explore all 22 worlds").waitForExistence(timeout: 12), "Back in Settings")
    }

    /// What Settings says about the icon.
    private var words: String {
        let row = app.descendants(matching: .any).matching(identifier: "home-screen-icon").firstMatch
        return row.exists ? row.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: ". ") : "nothing"
    }

    /// iOS's own message about the icon. It can belong to the app or to the system.
    @discardableResult
    private func dismissAlert(wait seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            for owner in [app, home] {
                let ok = owner.alerts.buttons.firstMatch
                if ok.exists { ok.tap(); return true }
            }
            usleep(200_000)
        } while Date() < end
        return false
    }

    /// Goes to the Home Screen and says which world's icon is there.
    private func look() throws -> (id: WorldID, isDarkVersion: Bool, distance: Double, next: Double) {
        XCUIDevice.shared.press(.home)
        let icon = home.icons.matching(NSPredicate(format: "label == %@", "Fableglass")).firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 10), "The app is on the Home Screen")
        for _ in 0..<4 where !icon.isHittable { home.swipeLeft() }
        XCTAssertTrue(icon.isHittable)
        // The new icon fades in.
        sleep(2)
        let shot = XCUIScreen.main.screenshot()
        let kept = XCTAttachment(screenshot: shot)
        kept.lifetime = .keepAlways
        add(kept)
        let ranked = try Self.compare(shot.image, icon.frame)
        return (ranked[0].id, ranked[0].isDark, ranked[0].distance, ranked.first { $0.id != ranked[0].id }?.distance ?? 0)
    }

    // MARK: Recognising

    /// Coarse enough to forgive a slightly different size, fine enough to tell 22 icons apart.
    private static let grid = 24

    private static func pixels(_ image: CGImage, _ part: CGRect) throws -> [Double] {
        var bytes = [UInt8](repeating: 0, count: grid * grid * 4)
        let piece = try XCTUnwrap(image.cropping(to: part))
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: grid, height: grid, bitsPerComponent: 8, bytesPerRow: grid * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.interpolationQuality = .medium
            context.draw(piece, in: CGRect(x: 0, y: 0, width: grid, height: grid))
        }
        return bytes.enumerated().compactMap { $0.offset % 4 == 3 ? nil : Double($0.element) }
    }

    private static let references: [(id: WorldID, isDark: Bool, pixels: [Double])] = {
        var found: [(WorldID, Bool, [Double])] = []
        for id in WorldID.allCases {
            for isDark in [false, true] {
                let name = id.rawValue + (isDark ? "-dark" : "")
                guard let url = Bundle(for: HomeScreenTests.self).url(forResource: name, withExtension: "png"), let image = UIImage(contentsOfFile: url.path)?.cgImage,
                      let values = try? pixels(image, CGRect(x: 0, y: 0, width: image.width, height: image.height)) else { continue }
                found.append((id, isDark, values))
            }
        }
        return found
    }()

    /// The element's frame holds the icon and its name, and their exact places vary between
    /// iOS versions. So the best position is searched for, and every drawing gets the same search.
    private static func compare(_ screen: UIImage, _ frame: CGRect) throws -> [(id: WorldID, isDark: Bool, distance: Double)] {
        XCTAssertEqual(references.count, 44, "A drawing of every icon to compare with")
        let image = try XCTUnwrap(screen.cgImage), scale = Double(image.width) / Double(screen.size.width)
        var best = [Double](repeating: .infinity, count: references.count)
        for side in stride(from: 54.0, through: min(76, frame.width + 4), by: 2) {
            for dy in stride(from: -2.0, through: max(0, frame.height - side), by: 1) {
                let part = CGRect(x: (frame.midX - side / 2) * scale, y: (frame.minY + dy) * scale, width: side * scale, height: side * scale)
                guard let seen = try? pixels(image, part) else { continue }
                for (i, reference) in references.enumerated() {
                    var sum = 0.0, n = 0.0
                    for y in 0..<grid { for x in 0..<grid {
                        // Leaves out the corners, which show the wallpaper.
                        guard hypot(Double(x) - 11.5, Double(y) - 11.5) < 11.5 else { continue }
                        for c in 0..<3 { sum += abs(seen[(y * grid + x) * 3 + c] - reference.pixels[(y * grid + x) * 3 + c]); n += 1 }
                    } }
                    best[i] = min(best[i], sum / n)
                }
            }
        }
        return zip(references, best).map { ($0.id, $0.isDark, $1) }.sorted { $0.distance < $1.distance }
    }

    // MARK: Tests

    func testEveryWorldReachesTheHomeScreen() throws {
        start()
        // Dark comes last, since a new installation starts there.
        for (i, id) in (WorldID.creative + [.light, .dark]).enumerated() {
            enter(id)
            let hadAlert = dismissAlert(wait: 12)
            let seen = try look()
            print(String(format: "HOME %@ | %@%@ is on the Home Screen, distance %.1f, next closest %.1f, alert %@", id.rawValue, seen.id.rawValue, seen.isDarkVersion ? " (dark version)" : "", seen.distance, seen.next, hadAlert ? "shown" : "not seen"))
            XCTAssertEqual(seen.id, id)
            XCTAssertLessThan(seen.distance, 22, "It isn't only the closest, but really that drawing")
            if i == 6 {
                // Closed completely and opened again: the same icon, and no needless message.
                app.terminate()
                app.launch()
                XCTAssertFalse(dismissAlert(wait: 5), "Nothing is asked for when the icon is right")
                XCTAssertEqual(try look().id, id)
            }
            app.activate()
            if i < 3 { XCTAssertFalse(dismissAlert(wait: 3), "Nor when coming back") }
            XCTAssertTrue(button("Settings").waitForExistence(timeout: 10))
            button("Settings").tap()
        }
    }

    func testSettingOffKeepsTheIcon() throws {
        start()
        enter(.vaporwave)
        dismissAlert(wait: 12)
        XCTAssertEqual(try look().id, .vaporwave)
        app.activate()
        let toggle = app.switches["Icon follows the world"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        toggle.tap()
        enter(.aurora)
        XCTAssertFalse(dismissAlert(wait: 5), "No change, so no message")
        XCTAssertEqual(try look().id, .vaporwave, "The icon stays as it was")

        app.terminate()
        app.launch()
        XCTAssertFalse(dismissAlert(wait: 5), "Still off after a restart")
        XCTAssertEqual(try look().id, .vaporwave)
        app.activate()
        button("Settings").tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        toggle.tap()
        XCTAssertTrue(dismissAlert(wait: 12))
        XCTAssertEqual(try look().id, .aurora, "On again, and it catches up")
        print("HOME setting | off kept Vaporwave while the world was Aurora, across a restart; on caught up")
    }

    /// Whether the dark version appears depends on how the Home Screen itself is set, so this reports what it sees.
    func testDarkAppearance() throws {
        start()
        for id in [WorldID.kawaii, .swissModern, .frutigerAero] {
            XCUIDevice.shared.appearance = .light
            enter(id)
            dismissAlert(wait: 12)
            let day = try look()
            XCUIDevice.shared.appearance = .dark
            let night = try look()
            print(String(format: "HOME appearance %@ | light: %@%@ %.1f | dark: %@%@ %.1f", id.rawValue, day.id.rawValue, day.isDarkVersion ? " dark version" : "", day.distance, night.id.rawValue, night.isDarkVersion ? " dark version" : "", night.distance))
            XCTAssertEqual(day.id, id)
            XCTAssertEqual(night.id, id)
            app.activate()
        }
        XCUIDevice.shared.appearance = .light
    }

    /// Either the icon changes, or the app says that it didn't.
    func testNewestIOS() throws {
        start()
        enter(.neoBrutalism)
        print("HOME says at first: \(words)")
        let hadAlert = dismissAlert(wait: 14)
        print("HOME says later: \(words)")
        let refused = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Restarting the iPhone")).firstMatch.waitForExistence(timeout: 8)
        let seen = try look()
        print(String(format: "HOME newest iOS %@ | alert %@, app reports a refusal: %@, showing %@ %.1f", UIDevice.current.systemVersion, hadAlert ? "shown" : "not seen", refused ? "yes" : "no", seen.id.rawValue, seen.distance))
        XCTAssertNotEqual(seen.id == .neoBrutalism, refused, "The app says exactly what happened")
    }
}
