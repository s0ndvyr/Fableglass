import SwiftUI
import UIKit
import XCTest
import WorldKit
@testable import Fableglass

/// Stands in for iOS, including the ways in which it is known to refuse.
@MainActor
final class FakeIcons: IconChanging {
    enum Fault {
        case busy, refused, ignored, silent
        /// The icon changes, but iOS answers with an error, as iOS 26.2 has been seen to do.
        case changedWithError
    }
    var supportsAlternateIcons = true
    /// What iOS tells the app. It can stay behind the Home Screen.
    var alternateIconName: String?
    /// What a person would see.
    private(set) var homeScreen: String?
    /// How long reports stay behind. Nil is for as long as the app is open.
    var lag: Double? = 0
    /// How long each answer takes, one for each request.
    var delays: [Double] = []
    /// Taken from the front, one for each request. When it's empty, requests succeed.
    var faults: [Fault] = []
    var alwaysFails: Fault?
    var delay = 0.0
    private(set) var requests: [String?] = []
    private(set) var lastRequest = Date.distantPast
    private(set) var isAsking = false
    private(set) var overlapped = false

    func setAlternateIconName(_ name: String?) async throws {
        overlapped = overlapped || isAsking
        isAsking = true
        defer { isAsking = false }
        requests.append(name)
        lastRequest = Date()
        let wait = delays.isEmpty ? delay : delays.removeFirst()
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        switch alwaysFails ?? (faults.isEmpty ? nil : faults.removeFirst()) {
        case .busy: throw NSError(domain: NSPOSIXErrorDomain, code: 35)
        case .refused: throw NSError(domain: "LSErrorDomain", code: -54)
        case .ignored: return
        case .silent: try? await Task.sleep(nanoseconds: 60_000_000_000)
        case .changedWithError:
            change(to: name)
            throw NSError(domain: NSPOSIXErrorDomain, code: 5)
        case nil: change(to: name)
        }
    }

    private func change(to name: String?) {
        homeScreen = name
        guard let lag else { return }
        if lag == 0 { alternateIconName = name; return }
        Task { try? await Task.sleep(nanoseconds: UInt64(lag * 1e9)); if homeScreen == name { alternateIconName = name } }
    }

    /// The app is opened again, and iOS tells it the truth.
    func restart() { alternateIconName = homeScreen }
}

/// Tells a frozen app from a frozen computer. A thread of its own wakes up twenty times a
/// second. If it wakes late, the whole simulator stood still. If only the main thread answers
/// late, it was the app.
final class Pulse: @unchecked Sendable {
    private let lock = NSLock()
    private var isStopped = false, computer = 0.0, app = 0.0

    init() {
        Thread.detachNewThread { [self] in
            var last = CACurrentMediaTime()
            while true {
                Thread.sleep(forTimeInterval: 0.05)
                let now = CACurrentMediaTime(), late = now - last - 0.05
                last = now
                lock.lock()
                computer = max(computer, late)
                let ends = isStopped
                lock.unlock()
                if ends { return }
                DispatchQueue.main.async { [self] in
                    let waited = CACurrentMediaTime() - now
                    lock.lock(); app = max(app, waited); lock.unlock()
                }
            }
        }
    }

    /// The longest pauses since the last time this was asked, in seconds.
    func read() -> (computer: Double, app: Double) {
        lock.lock()
        defer { (computer, app) = (0, 0); lock.unlock() }
        return (computer, app)
    }

    func stop() { lock.lock(); isStopped = true; lock.unlock() }
}

/// When the Home Screen icon is changed, when it is left alone, and what happens when iOS says no.
///
/// These use a stand-in for iOS. HomeScreenTests checks the real thing in a simulator.
@MainActor
final class IconTests: XCTestCase {
    private var suite = ""
    private var icons: FakeIcons!
    private var isInFront = true
    private let pace = IconKeeper.Pace(settle: 0.03, checks: [0.02, 0.05, 0.1], retries: [0.02, 0.04], front: 0.5, answer: 0.4)

    override func setUp() async throws {
        suite = "icons-" + UUID().uuidString
        icons = FakeIcons()
        isInFront = true
        UserDefaults(suiteName: suite)!.set(true, forKey: "hasSeenWelcome")
    }

    override func tearDown() async throws { UserDefaults.standard.removePersistentDomain(forName: suite) }

    /// A newly started app: everything it knows comes from storage and from iOS.
    private func launch(available: Set<String>? = nil) -> WorldKeeper {
        let settings = AppSettings(store: UserDefaults(suiteName: suite)!)
        let worlds = WorldKeeper(settings: settings) { world in
            IconKeeper(settings: settings, icons: icons, available: available ?? Set(WorldID.allCases.map(\.iconName)), pace: pace, isInFront: { [unowned self] in self.isInFront }, world: world)
        }
        worlds.icon.look()
        return worlds
    }

    private func choose(_ id: WorldID, in worlds: WorldKeeper) {
        worlds.settings.world = id
        worlds.settings.matchesPhone = false
        worlds.icon.follow()
    }

    /// The app that these tests run inside was started by iOS in the usual way, so its
    /// model was made before UIApplication existed. It must still reach the real one.
    func testTheRunningAppReachesIOS() async throws {
        // The window may still be on its way when this is the first test.
        for _ in 0..<100 where FableglassApp.running == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        let app = try XCTUnwrap(FableglassApp.running, "The app's window has appeared")

        // Tests make models of their own, and those come and go. They mustn't pass for the app's.
        var other: AppModel? = try AppModel()
        XCTAssertFalse(other === app)
        other = nil
        XCTAssertTrue(FableglassApp.running === app)

        let icon = app.worlds.icon
        XCTAssertTrue(icon.icons is SystemIcons, "The app asks iOS, not a stand-in")
        icon.look()
        XCTAssertNotEqual(icon.status, .unsupported, "Version 2.0 believed this on every iPhone, and never changed an icon")
        XCTAssertTrue(try XCTUnwrap(icon.icons).supportsAlternateIcons)
        XCTAssertEqual(icon.icons?.alternateIconName, UIApplication.shared.alternateIconName)
        XCTAssertEqual(icon.shown, WorldID(iconName: UIApplication.shared.alternateIconName), "It sees the icon that is really there")
        XCTAssertTrue(icon.report.contains("22 icons packaged"), icon.report)
    }

    func testEveryWorldBringsItsOwnIcon() async {
        let worlds = launch()
        for id in WorldID.creative + [.light, .dark] {
            choose(id, in: worlds)
            await worlds.icon.finish()
            XCTAssertEqual(icons.alternateIconName, "AppIcon-\(id.rawValue)")
            XCTAssertEqual(worlds.icon.shown, id)
            XCTAssertEqual(worlds.icon.status, .matching)
        }
        XCTAssertEqual(icons.requests.count, 22)
        XCTAssertFalse(icons.requests.contains(nil), "Dark is asked for by name, because clearing the icon isn't reliable on every iOS version")
    }

    func testNothingIsAskedForWhenTheIconIsRight() async {
        let worlds = launch()
        worlds.icon.appeared(afterBackground: true)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, [], "A new installation starts in Dark, and the main icon is Dark's")
        choose(.aurora, in: worlds)
        await worlds.icon.finish()
        for _ in 0..<5 { worlds.icon.follow(); worlds.icon.appeared(afterBackground: true) }
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 1, "iOS shows an alert for every request")
    }

    func testLaunchPutsAWrongIconRight() async {
        UserDefaults(suiteName: suite)!.set("kawaii", forKey: "world")
        let worlds = launch()
        XCTAssertEqual(worlds.icon.shown, .dark)
        worlds.icon.appeared(afterBackground: true)
        await worlds.icon.finish()
        XCTAssertEqual(icons.alternateIconName, "AppIcon-kawaii")

        let again = launch()
        XCTAssertEqual(again.icon.shown, .kawaii, "The next launch sees what's really there")
        XCTAssertEqual(again.icon.status, .matching)
        again.icon.appeared(afterBackground: true)
        await again.icon.finish()
        XCTAssertEqual(icons.requests.count, 1)
    }

    /// Theme and icon are one choice. This goes through the app's own window, for every world.
    func testChangingWorldsInTheAppBringsTheIconAlong() async throws {
        let store = UserDefaults(suiteName: suite)!
        // Turned off in 2.1. There is no such setting any more, so it mustn't linger.
        store.set(false, forKey: "iconFollowsWorld")
        let settings = AppSettings(store: store), model = try AppModel(settings: settings, icons: icons)
        settings.movesScenery = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView(showsOpening: false).environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        XCTAssertLessThanOrEqual(IconKeeper.Pace().settle, 0.1, "Asked for as soon as the world has appeared")
        var asked: [String] = [], slowest = 0.0
        let pulse = Pulse()
        defer { pulse.stop() }
        for id in WorldID.creative + [.light, .dark] {
            model.worlds.travel(to: id)
            for _ in 0..<400 where model.worlds.isTravelling { try await Task.sleep(nanoseconds: 20_000_000) }
            let arrived = Date()
            await model.worlds.icon.finish()
            // Measured to the request itself, since what a cloud Mac does afterwards says nothing about the app.
            let delay = icons.lastRequest.timeIntervalSince(arrived), pauses = pulse.read()
            slowest = max(slowest, delay)
            XCTAssertLessThan(delay, 3, "\(id): the icon arrives with the world")
            if max(pauses.computer, pauses.app) > 1 { print(String(format: "BENCH pause at %@ | the simulator stood still for %.1f s, the app for %.1f s", id.rawValue, pauses.computer, pauses.app)) }
            asked.append(id.iconName)
            XCTAssertEqual(model.worlds.current, id)
            XCTAssertEqual(icons.alternateIconName, id.iconName)
            XCTAssertEqual(model.worlds.icon.status, .matching)
        }
        print(String(format: "BENCH icon with its world | asked for at most %.2f s after the world appeared", slowest))
        XCTAssertEqual(icons.requests, asked, "One request for each change, since iOS shows a message for every one")
    }

    /// Coming from 2.2 build 6, where an icon could be chosen that didn't belong to the world.
    func testASeparatelyChosenIconRejoinsItsWorldOnce() async {
        UserDefaults(suiteName: suite)!.set("aurora", forKey: "world")
        icons.alternateIconName = "AppIcon-kawaii"
        for _ in 0..<3 {
            let worlds = launch()
            worlds.icon.appeared(afterBackground: true)
            await worlds.icon.finish()
            XCTAssertEqual(worlds.icon.shown, .aurora)
        }
        XCTAssertEqual(icons.requests, ["AppIcon-aurora"])
    }

    func testOnlyTheLastOfManyQuickChoicesIsAskedFor() async {
        let worlds = launch()
        for id in WorldID.allCases { choose(id, in: worlds) }
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, ["AppIcon-abyss"])
    }

    func testChangingAgainWhileIOSIsStillAsking() async {
        let worlds = launch()
        icons.delay = 0.1
        choose(.aurora, in: worlds)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(icons.isAsking)
        choose(.hilltop, in: worlds)
        choose(.tokyoNights, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, ["AppIcon-aurora", "AppIcon-tokyoNights"])
        XCTAssertFalse(icons.overlapped, "One request at a time")
        XCTAssertEqual(worlds.icon.status, .matching)
    }

    func testABusyIOSIsAskedAgainThenLeftInPeace() async {
        let worlds = launch()
        icons.faults = [.busy, .busy]
        choose(.zenGarden, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 3)
        XCTAssertEqual(worlds.icon.status, .matching)

        icons.alwaysFails = .busy
        choose(.deepSpace, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 6, "Three tries, then no more")
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: true, code: "NSPOSIXErrorDomain 35"))
        XCTAssertEqual(worlds.icon.shown, .zenGarden)
        XCTAssertTrue(worlds.icon.report.contains("35"))
        XCTAssertEqual(worlds.current, .deepSpace, "A refused icon doesn't undo the world")
        worlds.icon.appeared(afterBackground: false)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 6, "An alert closing isn't a reason to ask again")

        icons.alwaysFails = nil
        worlds.icon.appeared(afterBackground: true)
        await worlds.icon.finish()
        XCTAssertEqual(icons.alternateIconName, "AppIcon-deepSpace", "Coming back to the app is")
        XCTAssertEqual(worlds.icon.status, .matching)
    }

    func testOtherRefusalsAndSilence() async {
        let worlds = launch()
        icons.faults = [.refused]
        choose(.neonRiot, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "LSErrorDomain -54"))
        XCTAssertEqual(icons.requests.count, 1)

        icons.faults = [.ignored]
        worlds.icon.follow()
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "yes"), "iOS saying yes isn't proof")

        icons.faults = [.silent]
        worlds.icon.follow()
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "nothing"), "An answer that never comes doesn't leave it stuck")

        worlds.icon.follow()
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .matching)
    }

    func testDevicesAndBuildsWithoutTheIcon() async {
        let incomplete = launch(available: ["AppIcon-light", "AppIcon-dark"])
        choose(.abyss, in: incomplete)
        await incomplete.icon.finish()
        XCTAssertEqual(icons.requests, [], "iOS is never asked for an icon that isn't there")
        XCTAssertEqual(incomplete.icon.status, .missing)
        choose(.light, in: incomplete)
        await incomplete.icon.finish()
        XCTAssertEqual(incomplete.icon.status, .matching)

        icons.supportsAlternateIcons = false
        let worlds = launch()
        choose(.aurora, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .unsupported)
        XCTAssertEqual(icons.requests.count, 1)
    }

    func testMatchIPhoneUsesTheIconThatFollowsByItself() async {
        let worlds = launch()
        worlds.phoneIsDark = true
        worlds.matchPhone(true)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, ["AppIcon-light"])
        for isDark in [false, true, false] { worlds.phoneIsDark = isDark; worlds.icon.appeared(afterBackground: true); await worlds.icon.finish() }
        XCTAssertEqual(icons.requests.count, 1, "No alert at sunset")
    }

    func testItWaitsForTheAppToBeInFront() async {
        let worlds = launch()
        isInFront = false
        choose(.aurora, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, [])
        XCTAssertEqual(worlds.icon.status, .waiting)
        isInFront = true
        worlds.icon.appeared(afterBackground: false)
        await worlds.icon.finish()
        XCTAssertEqual(icons.alternateIconName, "AppIcon-aurora")
    }

    func testChoosingAFirstWorldIsNotInterrupted() async {
        UserDefaults(suiteName: suite)!.set(false, forKey: "hasSeenWelcome")
        let worlds = launch()
        for id in [WorldID.kawaii, .abyss, .aurora] { choose(id, in: worlds); await worlds.icon.finish() }
        XCTAssertEqual(icons.requests, [])
        worlds.settings.hasSeenWelcome = true
        worlds.icon.follow()
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, ["AppIcon-aurora"])
    }

    func testChangingIconsTouchesNothingElse() async {
        let store = UserDefaults(suiteName: suite)!
        for (key, value) in ["destination": "library", "sort": "name", "usesList": true, "detectsCards": true, "movesScenery": false, "lastFolder": "kept"] as [String: Any] { store.set(value, forKey: key) }
        let worlds = launch()
        icons.faults = [.busy, .refused]
        for id in [WorldID.aurora, .kawaii, .swissModern] { choose(id, in: worlds); await worlds.icon.finish() }
        let after = AppSettings(store: store)
        XCTAssertEqual(after.world, .swissModern)
        XCTAssertEqual(after.destination, .library)
        XCTAssertEqual(after.sort, .name)
        XCTAssertTrue(after.usesList && after.detectsCards && !after.movesScenery && after.hasSeenWelcome)
        XCTAssertEqual(store.string(forKey: "lastFolder"), "kept")
    }

    // MARK: When iOS's reports can't be believed

    private let main: String? = nil

    /// Every world, there and back, while iOS never reports a change until the app is opened again.
    func testEveryIconArrivesEvenIfIOSNeverReportsIt() async {
        icons.lag = nil
        let worlds = launch()
        for id in WorldID.creative + [.light, .dark, .abyss, .dark, .y2kCyber] {
            choose(id, in: worlds)
            await worlds.icon.finish()
            XCTAssertEqual(WorldID(iconName: icons.homeScreen), id, "The Home Screen has the chosen world's icon")
            // iOS says Dark throughout, so about Dark it is right.
            if id == .dark { XCTAssertEqual(worlds.icon.status, .matching); continue }
            XCTAssertNotEqual(worlds.icon.status, .matching, "It can't know, so it doesn't say so")
        }
        XCTAssertEqual(icons.requests.count, 25)
        icons.restart()
        let again = launch()
        again.icon.appeared(afterBackground: true)
        await again.icon.finish()
        XCTAssertEqual(again.icon.status, .matching)
        XCTAssertEqual(again.icon.shown, .y2kCyber)
        XCTAssertEqual(icons.requests.count, 25, "Nothing to put right, so no message from iOS")
    }

    func testAReportThatComesLateIsWaitedFor() async {
        icons.lag = 0.08
        let worlds = launch()
        choose(.y2kCyber, in: worlds)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(worlds.icon.status, .waiting)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .matching)
        XCTAssertEqual(icons.requests.count, 1)
    }

    /// Doubt ends because iOS reports something new, and not for any other reason.
    func testDoubtOnlyEndsWhenIOSReportsTheIcon() async {
        icons.lag = 0.35
        let worlds = launch()
        choose(.aurora, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "yes"))
        for _ in 0..<3 { worlds.icon.look(); worlds.icon.appeared(afterBackground: false); worlds.icon.appeared(afterBackground: true) }
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "yes"))
        XCTAssertEqual(icons.requests.count, 1, "Looking doesn't bring up iOS's message again")
        try? await Task.sleep(nanoseconds: 500_000_000)
        // Chosen again after iOS has caught up: nothing to ask for.
        choose(.aurora, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .matching)
        XCTAssertEqual(worlds.icon.shown, .aurora)
        XCTAssertEqual(icons.requests.count, 1)
    }

    func testAnErrorAlthoughTheIconChanged() async {
        icons.faults = [.changedWithError]
        let worlds = launch()
        choose(.neoBrutalism, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .matching, "The icon is right, whatever the answer was")
        XCTAssertEqual(icons.requests.count, 1)
    }

    /// The first request's answer comes after a second one has been made and settled.
    func testAnOldAnswerCannotOverwriteANewerChoice() async {
        // Longer than anyone waits for an answer.
        icons.delays = [0.9, 0]
        let worlds = launch()
        choose(.hilltop, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "nothing"))
        choose(.tokyoNights, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .matching)
        XCTAssertEqual(icons.homeScreen, "AppIcon-tokyoNights")
        // Now Hilltop arrives, late. It is noticed, and put right.
        try? await Task.sleep(nanoseconds: 700_000_000)
        await worlds.icon.finish()
        XCTAssertEqual(icons.homeScreen, "AppIcon-tokyoNights")
        XCTAssertEqual(worlds.icon.status, .matching)
        XCTAssertEqual(icons.requests, ["AppIcon-hilltop", "AppIcon-tokyoNights", "AppIcon-tokyoNights"])
    }

    func testManyQuickChangesInDifferentOrders() async {
        var random = SystemRandomNumberGenerator()
        for lag in [0, 0.03, nil] as [Double?] {
            icons = FakeIcons()
            icons.lag = lag
            icons.delay = 0.01
            let worlds = launch()
            var last = WorldID.dark
            for _ in 0..<40 {
                last = WorldID.allCases.randomElement(using: &random) ?? .dark
                choose(last, in: worlds)
                if Bool.random(using: &random) { try? await Task.sleep(nanoseconds: UInt64.random(in: 0...60_000_000)) }
            }
            await worlds.icon.finish()
            XCTAssertEqual(WorldID(iconName: icons.homeScreen), last, "Reports \(lag.map { "\($0) s late" } ?? "never")")
            XCTAssertFalse(icons.overlapped, "One request at a time")
        }
    }

    /// The main icon has no name. It is Dark's picture, and counts as Dark's.
    func testTheMainIcon() async {
        let worlds = launch()
        XCTAssertEqual(worlds.icon.status, .matching)
        choose(.dark, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, [], "It is already there")
        choose(.vaporwave, in: worlds)
        await worlds.icon.finish()
        choose(.dark, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests, ["AppIcon-vaporwave", "AppIcon-dark"])
        // iOS says Dark while the Home Screen shows something else. Asking for the same name might be skipped.
        icons.lag = nil
        choose(.abyss, in: worlds)
        await worlds.icon.finish()
        choose(.dark, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.last, .some(main))
        XCTAssertEqual(WorldID(iconName: icons.homeScreen), .dark)
    }

    func testLeavingTheAppDuringARequest() async {
        icons.delay = 0.15
        let worlds = launch()
        choose(.mediterranean, in: worlds)
        try? await Task.sleep(nanoseconds: 80_000_000)
        isInFront = false
        worlds.icon.appeared(afterBackground: false)
        await worlds.icon.finish()
        isInFront = true
        worlds.icon.appeared(afterBackground: true)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 1)
        XCTAssertEqual(worlds.icon.status, .matching)
    }

    /// iOS's own alert makes the app inactive and active again. That used to be able to start another request.
    func testAnAlertClosingDoesNotLeadToAnother() async {
        icons.alwaysFails = .refused
        icons.delay = 0.05
        let worlds = launch()
        choose(.kawaii, in: worlds)
        for _ in 0..<12 { try? await Task.sleep(nanoseconds: 20_000_000); worlds.icon.appeared(afterBackground: false) }
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 1)
        XCTAssertEqual(worlds.icon.status, .unconfirmed(busy: false, code: "LSErrorDomain -54"))
        // Choosing the world that is already on is another try.
        icons.alwaysFails = nil
        choose(.kawaii, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(worlds.icon.status, .matching)
        choose(.kawaii, in: worlds)
        await worlds.icon.finish()
        XCTAssertEqual(icons.requests.count, 2, "And once it is right, choosing it again does nothing")
    }

    func testTheReportSaysWhatIOSSaid() async {
        icons.faults = [.refused]
        let worlds = launch()
        choose(.zenGarden, in: worlds)
        await worlds.icon.finish()
        let report = worlds.icon.report
        for part in ["Wanted: AppIcon-zenGarden", "iOS reports: main icon", "In doubt", "asked for AppIcon-zenGarden", "LSErrorDomain -54"] { XCTAssertTrue(report.contains(part), "\(part) in: \(report)") }
    }
}
