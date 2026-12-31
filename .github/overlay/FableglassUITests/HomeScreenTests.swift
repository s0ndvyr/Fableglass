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
    private var t: Tester!
    private var app: XCUIApplication { t.app }
    private var home: XCUIApplication { t.home }

    override func setUp() async throws {
        continueAfterFailure = true
        t = Tester()
    }

    /// Changes the world, and nothing else, then answers iOS's message. Says whether there was one.
    private func change(to id: WorldID, wait seconds: Double = 12) -> Bool {
        t.tap(t.button("Settings"), "Settings")
        // The gallery's button is at the top.
        for _ in 0..<4 where !t.button("Explore all 22 worlds").isHittable { app.swipeDown() }
        t.enter(id)
        return t.dismissAlert(wait: seconds)
    }

    private struct Missing: Error, CustomStringConvertible { let description = "The app's icon wasn't found on the Home Screen" }

    /// Goes to the Home Screen and says which world's icon is there.
    private func look() throws -> (id: WorldID, isDarkVersion: Bool, distance: Double, next: Double) {
        let icon = home.icons.matching(NSPredicate(format: "label == %@", "Fableglass")).firstMatch
        // The first press leaves the app, the second goes to the first page. On a new
        // simulator the icon can take a while to appear, and may be on a later page.
        for attempt in 0..<4 where !(icon.exists && icon.isHittable) || attempt == 0 {
            XCUIDevice.shared.press(.home)
            sleep(2)
            XCUIDevice.shared.press(.home)
            sleep(2)
            for _ in 0..<3 where !(icon.exists && icon.isHittable) { home.swipeLeft(); sleep(1) }
        }
        // Without the icon in view, whatever is compared below means nothing.
        guard icon.exists, icon.isHittable else { throw Missing() }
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
        t.start()
        // Dark comes last, since a new installation starts there.
        for (i, id) in (WorldID.creative + [.light, .dark]).enumerated() {
            let hadAlert = change(to: id), seen = try look()
            print(String(format: "HOME %@ | %@%@ is on the Home Screen, distance %.1f, next closest %.1f, alert %@", id.rawValue, seen.id.rawValue, seen.isDarkVersion ? " (dark version)" : "", seen.distance, seen.next, hadAlert ? "shown" : "not seen"))
            XCTAssertEqual(seen.id, id)
            XCTAssertLessThan(seen.distance, 22, "It isn't only the closest, but really that drawing")
            if i == 6 {
                // Closed completely and opened again: the same icon, and no message.
                app.terminate()
                app.launch()
                XCTAssertFalse(t.dismissAlert(wait: 5), "Nothing is asked for when the icon is right")
                XCTAssertEqual(try look().id, id)
            }
            app.activate()
            if i < 3 { XCTAssertFalse(t.dismissAlert(wait: 3), "Nor when coming back") }
            XCTAssertTrue(t.button("Settings").waitForExistence(timeout: 10))
        }
    }

    /// Whether the dark version appears depends on how the Home Screen itself is set, so this reports what it sees.
    func testDarkAppearance() throws {
        t.start()
        for id in [WorldID.kawaii, .swissModern, .frutigerAero] {
            XCUIDevice.shared.appearance = .light
            _ = change(to: id)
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

    /// The steps from the report that led to 2.3: Y2K Cyber, then back to Dark, then others. Simulators
    /// with this iOS often refuse, so this prints what the Home Screen shows. The app never comments on it.
    func testNewestIOS() throws {
        t.start()
        for (i, id) in [WorldID.y2kCyber, .dark, .neoBrutalism, .y2kCyber].enumerated() {
            let hadAlert = change(to: id, wait: 8)
            sleep(5)
            for word in ["confirm", "accept", "try again", "restarting the iphone"] {
                XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", word)).firstMatch.exists, "Settings says “\(word)”")
            }
            let seen = try look()
            print(String(format: "HOME newest iOS %@ | chose %@, alert %@, showing %@ %.1f", UIDevice.current.systemVersion, id.rawValue, hadAlert ? "shown" : "not seen", seen.id.rawValue, seen.distance))
            if i == 0 { XCTAssertEqual(seen.id, id, "A fresh simulator accepts the first change") }
            app.activate()
            XCTAssertTrue(t.button("Settings").waitForExistence(timeout: 10))
        }
    }
}
