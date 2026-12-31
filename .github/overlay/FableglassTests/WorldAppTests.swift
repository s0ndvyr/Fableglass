import SwiftUI
import Vision
import XCTest
import CameraCore
import WorldKit
@testable import Fableglass

/// Everything about worlds that needs a real iOS to check.
@MainActor
final class WorldAppTests: XCTestCase {
    private var folder: URL!
    private var suite = ""
    private var windows: [UIWindow] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Worlds-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "test-" + UUID().uuidString
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func store(_ values: [String: Any] = [:]) -> UserDefaults {
        let store = UserDefaults(suiteName: suite)!
        for (key, value) in values { store.set(value, forKey: key) }
        return store
    }

    private func show<V: View>(_ view: V) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; await pause(0.01) }
        return done()
    }

    /// What is on screen, one pixel per point.
    private struct Shot {
        let width: Int, height: Int
        var bytes: [UInt8]
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * width + x) * 4; return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) }
        /// Average difference from another picture inside a rectangle, 0 to 255.
        func difference(_ other: Shot, _ r: CGRect) -> Double {
            var sum = 0, n = 0
            for y in max(0, Int(r.minY))..<min(height, Int(r.maxY)) { for x in max(0, Int(r.minX))..<min(width, Int(r.maxX)) {
                let (a, b) = (pixel(x, y), other.pixel(x, y))
                sum += abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2); n += 3
            } }
            return n == 0 ? 0 : Double(sum) / Double(n)
        }
        var colors: Int { var seen: Set<Int> = []; for i in stride(from: 0, to: bytes.count, by: 4 * 7) { seen.insert(Int(bytes[i] >> 3) << 10 | Int(bytes[i + 1] >> 3) << 5 | Int(bytes[i + 2] >> 3)) }; return seen.count }
    }

    private func shoot(_ window: UIWindow) throws -> Shot {
        let (w, h) = (Int(window.bounds.width), Int(window.bounds.height))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            UIGraphicsPopContext()
        }
        return Shot(width: w, height: h, bytes: bytes)
    }

    private func find<T>(_ type: T.Type, in controller: UIViewController?) -> T? {
        guard let controller else { return nil }
        if let found = controller as? T { return found }
        return controller.children.lazy.compactMap { self.find(type, in: $0) }.first
    }

    // MARK: Ingredients

    func testEveryFontAndSymbolExists() {
        for world in Worlds.all {
            for spec in [world.type.title, world.type.heading, world.type.body] {
                if let name = spec.name { XCTAssertNotNil(UIFont(name: name, size: 17), "\(world.name) needs the font \(name)") }
            }
            let s = world.symbols
            for name in [s.explore, s.library, s.transfers, s.settings, s.selected] { XCTAssertNotNil(UIImage(systemName: name), "\(world.name) needs the symbol \(name)") }
        }
    }

    func testEveryIconIsInTheApp() throws {
        let icons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternates = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: Any])
        XCTAssertEqual(Set(alternates.keys), Set(WorldID.allCases.map(\.iconName)), "One icon for each world, and no others")
        XCTAssertEqual(IconKeeper.packaged, Set(alternates.keys))
        XCTAssertEqual((icons["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertTrue(UIApplication.shared.supportsAlternateIcons)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, Brand.name)
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.example.darkslide", "A new identifier would install as a separate app and lose the library")
    }

    /// Titles and tab names have to fit the narrowest iPhone without shrinking past what the layout allows.
    func testNamesFitInEveryWorld() {
        func width(_ text: String, _ spec: FontSpec, _ size: Double) -> Double {
            let font = spec.name.flatMap { UIFont(name: $0, size: size * spec.scale) } ?? .systemFont(ofSize: size, weight: .bold)
            let shown = spec.uppercase ? text.uppercased() : text
            return (shown as NSString).size(withAttributes: [.font: font]).width + spec.tracking * size / 34 * Double(text.count)
        }
        for world in Worlds.all {
            let bar = world.tabBar(375, safeBottom: 34)
            for tab in AppTab.allCases { XCTAssertLessThan(width(tab.title, world.type.body, 11) * 0.62, bar.items[tab.rawValue].width - 10, "\(world.name): \(tab.title)") }
            for title in ["Transfers", Brand.name] { XCTAssertLessThan(width(title, world.type.title, 34), 300, "\(world.name): \(title)") }
            let worst = AppTab.allCases.map { width($0.title, world.type.body, 11) / (bar.items[$0.rawValue].width - 10) }.max() ?? 0
            if worst > 1 { print(String(format: "NOTE %@ shrinks its longest tab name to %.0f%%", world.name, 100 / worst)) }
        }
    }

    // MARK: Settings

    func testEarlierSettingsCarryOver() {
        let light = AppSettings(store: store(["appearance": "light", "destination": "library", "sort": "name", "usesList": true, "detectsCards": true]))
        XCTAssertEqual(light.world, .light)
        XCTAssertEqual(light.destination, .library)
        XCTAssertEqual(light.sort, .name)
        XCTAssertTrue(light.usesList && light.detectsCards && light.isUpdated && !light.matchesPhone)
    }

    func testMatchIPhoneCarriesOver() {
        let settings = AppSettings(store: store(["appearance": "system"])), keeper = WorldKeeper(settings: settings, icons: nil)
        XCTAssertTrue(settings.matchesPhone)
        keeper.phoneIsDark = false
        XCTAssertEqual(keeper.current, .light)
        keeper.phoneIsDark = true
        XCTAssertEqual(keeper.current, .dark)
    }

    func testChoiceIsRememberedAndUnknownOnesFallBack() {
        let fresh = AppSettings(store: store())
        XCTAssertEqual(fresh.world, .dark)
        XCTAssertFalse(fresh.isUpdated)
        for id in WorldID.allCases {
            fresh.world = id
            XCTAssertEqual(AppSettings(store: store()).world, id)
        }
        XCTAssertEqual(AppSettings(store: store(["world": "somethingFromVersion9"])).world, .dark)
        fresh.world = .kawaii
        XCTAssertEqual(store().string(forKey: "appearance"), "light", "Version 1.1 can still read this if reinstalled")
    }

    // MARK: On screen

    /// Shows all four screens in every world, and checks that the mark is on the current tab and nowhere else.
    func testEveryWorldShowsEveryScreen() async throws {
        let settings = AppSettings(store: store(["hasSeenWelcome": true])), model = try AppModel(settings: settings, icons: nil)
        settings.movesScenery = false
        let window = try show(RootView(showsOpening: false).environment(model))
        await pause(0.8)
        let size = window.bounds.size, safe = window.safeAreaInsets.bottom
        for world in Worlds.all {
            settings.world = world.id
            _ = await SceneShelf.draw(.init(world: world.id, width: Int(size.width), height: Int(size.height), whole: true))
            // Moving between a dark and a light world fades for a moment.
            await pause(0.9)
            let bar = WorldTabBar.layout(world, width: size.width, safeBottom: safe), top = size.height - safe - bar.height
            var shots: [Shot] = []
            for tab in AppTab.allCases {
                model.tab = tab
                await pause(world.change.seconds + 0.5)
                let shot = try shoot(window)
                XCTAssertGreaterThan(shot.colors, 12, "\(world.name) \(tab.title) is almost blank")
                shots.append(shot)
            }
            for tab in AppTab.allCases {
                let other = shots[(tab.rawValue + 2) % 4], mine = shots[tab.rawValue]
                func area(_ i: Int) -> CGRect { let p = bar.items[i]; return CGRect(x: p.icon.x - 18, y: top + 2, width: 36, height: p.icon.y + 14) }
                let here = mine.difference(other, area(tab.rawValue)), elsewhere = mine.difference(other, area((tab.rawValue + 1) % 4))
                XCTAssertGreaterThan(here, elsewhere + 1.5, "\(world.name) doesn't clearly mark \(tab.title) (\(here) against \(elsewhere))")
            }
            model.tab = .explore
        }
        print("BENCH worlds | all 22 showed all 4 screens")
    }

    /// Sheets, the gallery, the welcome and About, in every world, also with very large text.
    func testEverySheetInEveryWorld() async throws {
        let settings = AppSettings(store: store()), model = try AppModel(settings: settings, icons: nil)
        let photo = folder.appendingPathComponent("IMG_0001.JPG")
        try TestCard.photo(width: 600, height: 400).write(to: photo)
        let source = try FolderSource(root: folder)
        var items: [MediaItem] = []
        _ = try source.scan { items += $0 }
        let item = try XCTUnwrap(items.first)
        let screens: [(String, AnyView)] = [
            ("Import", AnyView(ImportSheet(items: [item], origin: { _ in .card }) {})),
            ("Convert", AnyView(ConvertSheet(items: [item], source: source, origin: { _ in .card }) {})),
            ("Information", AnyView(InfoPanel(item: item, source: source))),
            ("Compatibility", AnyView(CompatibilityView())),
            ("About", AnyView(AboutView())),
            ("Welcome", AnyView(WelcomeView())),
            ("Viewer", AnyView(MediaViewer(items: [item], startAt: item.id, source: source, isCard: true, onImport: { _ in }, onConvert: { _ in }))),
        ]
        for world in Worlds.all {
            settings.world = world.id
            for (name, view) in screens {
                let window = try show(view.environment(model).environment(\.worldID, world.id).environment(\.savesPower, true))
                await pause(0.12)
                XCTAssertGreaterThan(try shoot(window).colors, 6, "\(world.name) \(name) is almost blank")
                window.isHidden = true
                window.rootViewController = nil
                windows.removeAll { $0 === window }
            }
            for (name, view) in [screens[0], screens[4], screens[5]] {
                let host = UIHostingController(rootView: view.environment(model).environment(\.worldID, world.id).dynamicTypeSize(.accessibility5))
                let size = host.sizeThatFits(in: CGSize(width: 375, height: 667))
                XCTAssert(size.width <= 375.5, "\(world.name) \(name) is wider than the screen with very large text")
            }
            for screen in PreviewScreen.allCases {
                let window = try show(PreviewPhone(id: world.id, screen: screen, height: 500).environment(\.worldID, world.id))
                await pause(0.06)
                XCTAssertGreaterThan(try shoot(window).colors, 6, "\(world.name) \(screen.rawValue) preview is almost blank")
                window.isHidden = true
                window.rootViewController = nil
                windows.removeAll { $0 === window }
            }
        }
        let gallery = try show(WorldGallery(isPresented: .constant(true), startAt: .aurora).environment(model))
        await pause(1)
        XCTAssertGreaterThan(try shoot(gallery).colors, 60)
    }

    /// The point of it all: worlds change while files are being imported, and
    /// neither the import nor where you are is disturbed.
    func testChangingWorldsDuringAnImport() async throws {
        let card = folder.appendingPathComponent("EOS_DIGITAL"), count = 150
        try TestCard.make(at: card, count: count, photos: [TestCard.photo(width: 3000, height: 2000), TestCard.photo(width: 3000, height: 2000, seed: 2)])
        let settings = AppSettings(store: store(["hasSeenWelcome": true])), icons = FakeIcons(), model = try AppModel(settings: settings, icons: icons)
        await model.reload()
        let already = Set(model.library.map(\.id))
        let window = try show(RootView(showsOpening: false).environment(model))
        model.card.open(folder: card, remember: false)
        let isReady = await wait(20) { model.card.items.count == count && model.card.state == .ready(name: "EOS_DIGITAL") }
        XCTAssertTrue(isReady)
        await pause(0.5)
        model.tab = .transfers
        await pause(0.6)
        let pages = try XCTUnwrap(find(PagesController.self, in: window.rootViewController)), explore = pages.host(.explore), transfers = pages.host(.transfers)

        model.transfers.add(model.card.items.map { TransferJob(item: $0, destination: .library, allowDuplicate: true) })
        let begin = Date()
        var visited = 0
        for id in [WorldID.aurora, .neoBrutalism, .terminal98, .kawaii, .abyss, .dark] {
            model.worlds.travel(to: id, from: CGPoint(x: 200, y: 400))
            let arrived = await wait(8) { !model.worlds.isTravelling && model.worlds.current == id }
            XCTAssertTrue(arrived, "\(id) was reached")
            if model.transfers.remaining > 0 { visited += 1 }
        }
        let isDone = await wait(90) { model.transfers.remaining == 0 && model.transfers.snapshot.jobs.count == count }
        XCTAssertTrue(isDone)
        print(String(format: "BENCH worlds during import | %d of 6 changes happened while files were copying, %d files in %.1f s", visited, count, Date().timeIntervalSince(begin)))
        XCTAssertGreaterThan(visited, 0)
        XCTAssertTrue(model.transfers.snapshot.jobs.allSatisfy { $0.state == .completed })
        XCTAssertEqual(model.transfers.snapshot.batch.fraction, 1, accuracy: 0.0001)
        XCTAssertEqual(model.tab, .transfers)
        XCTAssertTrue(pages.host(.explore) === explore && pages.host(.transfers) === transfers, "Screens are kept, not rebuilt")
        await pause(0.7)
        await model.reload()
        let added = model.library.filter { !already.contains($0.id) }
        XCTAssertEqual(added.count, count)
        let source = try FolderSource(root: card)
        for entry in added.prefix(8) {
            let original = try XCTUnwrap(entry.source)
            XCTAssertEqual(try Data(contentsOf: model.libraryStore.url(for: entry)), try Data(contentsOf: source.url(for: original)))
        }
        try await model.deleteFromLibrary(Set(added.map(\.id)))
        await model.worlds.icon.finish()
        XCTAssertEqual(WorldID(iconName: icons.alternateIconName), .dark, "The icon ended where the world did")
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: card.path).filter { $0.hasSuffix(".JPG") }.count, count, "The card is untouched")
    }

    func testSceneryStopsWhenNobodyIsLooking() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        windows.append(window)
        let view = SceneView(frame: window.bounds)
        controller.view.addSubview(view)
        view.show(.aurora, moves: true)
        let isMoving = await wait(5) { view.spriteCount > 0 }
        XCTAssertTrue(isMoving && view.hasPicture)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertTrue(view.isStopped)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(view.isStopped)
        view.show(.aurora, moves: false)
        let isStill = await wait(5) { view.spriteCount == 0 && view.hasPicture }
        XCTAssertTrue(isStill, "Reduce Motion and Low Power Mode show one still picture")
        view.removeFromSuperview()
        XCTAssertFalse(view.hasPicture, "Pictures are released off screen")
    }

    // MARK: Reading

    private struct Line { let text: String; let box: CGRect }

    /// Reads the screen the way a person would: from the picture, not the code.
    private func read(_ window: UIWindow) throws -> [Line] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
        let size = window.bounds.size
        return (request.results ?? []).compactMap { found in
            let b = found.boundingBox
            return found.topCandidates(1).first.map { Line(text: $0.string, box: CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height, width: b.width * size.width, height: b.height * size.height)) }
        }.sorted { $0.box.minY < $1.box.minY }
    }

    /// Every world's text has to be readable from the screen itself, over its own scenery and in its own type.
    func testTextIsReadableOnScreenInEveryWorld() async throws {
        let settings = AppSettings(store: store(["hasSeenWelcome": true])), model = try AppModel(settings: settings, icons: nil)
        settings.movesScenery = false
        let window = try show(RootView(showsOpening: false).environment(model)), size = window.bounds.size
        await pause(0.8)
        var total = 0, found = 0
        for world in Worlds.all {
            settings.world = world.id
            _ = await SceneShelf.draw(.init(world: world.id, width: Int(size.width), height: Int(size.height), whole: true))
            var missed: [String] = []
            for (tab, words) in [(AppTab.explore, ["explore", "connect your card", "find my card", "choose it myself", "library", "transfers", "settings"]),
                                 (.settings, ["settings", "match iphone", "moving scenery", "explore all 22 worlds"])] {
                model.tab = tab
                await pause(1)
                let lines = try read(window), all = lines.map { $0.text.lowercased() }.joined(separator: " | ")
                for word in words { total += 1; if all.contains(word) { found += 1 } else { missed.append(word) } }
                for line in lines where line.text.hasSuffix("…") || line.text.hasSuffix("...") { XCTFail("\(world.name) \(tab.title) cuts off “\(line.text)”") }
                for line in lines { XCTAssert(line.box.minX > -2 && line.box.maxX < size.width + 2, "\(world.name): “\(line.text)” leaves the screen") }
                if [.dark, .neoBrutalism, .kawaii, .darkAcademia].contains(world.id) {
                    print("NOTE screen \(world.name) \(tab.title) | " + lines.map { "\(Int($0.box.minX)),\(Int($0.box.minY)) \(Int($0.box.width))x\(Int($0.box.height)) \($0.text)" }.joined(separator: " | "))
                }
            }
            if !missed.isEmpty { print("NOTE \(world.name): not read: \(missed.joined(separator: ", "))") }
            XCTAssertLessThanOrEqual(missed.count, 3, "\(world.name) is hard to read: \(missed)")
        }
        print("BENCH reading | \(found) of \(total) phrases read from the screen across 22 worlds")
    }

    /// Whatever iOS does with the icon, Settings says nothing about it and looks the same.
    func testSettingsNeverMentionsTheIcon() async throws {
        let settings = AppSettings(store: store(["hasSeenWelcome": true])), icons = FakeIcons(), model = try AppModel(settings: settings, icons: icons)
        settings.movesScenery = false
        model.tab = .settings
        let window = try show(RootView(showsOpening: false).environment(model))
        await pause(1)
        var asked: [String?] = []
        for id in WorldID.creative + [.light, .dark] {
            // First everything goes well, then iOS refuses the same icon.
            icons.alwaysFails = nil
            settings.world = id
            model.worlds.icon.follow()
            await model.worlds.icon.finish()
            asked.append(id.iconName)
            XCTAssertEqual(icons.alternateIconName, id.iconName, "The icon is still changed")
            XCTAssertEqual(model.worlds.icon.status, .matching)
            await pause(0.7)
            let calm = try read(window)

            icons.alwaysFails = .refused
            // Never Dark, which the app would then ask for by its other name, the main icon.
            icons.alternateIconName = id == .light ? "AppIcon-aurora" : "AppIcon-light"
            model.worlds.icon.follow()
            await model.worlds.icon.finish()
            asked.append(id.iconName)
            guard case .unconfirmed = model.worlds.icon.status else { return XCTFail("\(id): iOS was meant to refuse") }
            await pause(0.4)
            let refused = try read(window), text = refused.map { $0.text.lowercased() }.joined(separator: " | ")
            for word in ["explore all 22 worlds", "match iphone", "moving scenery"] where !text.contains(word) { print("NOTE \(Worlds[id].name): not read: \(word) in \(text)") }
            for word in ["confirm", "accepting", "accepted", "try again", "restarting", "home screen", " icon"] { XCTAssertFalse(text.contains(word), "\(Worlds[id].name) shows “\(word)”: \(text)") }
            // Nothing has moved, so there is no gap or extra row either.
            // The title is left out, because one world's has a blinking cursor.
            let (before, after) = (calm.filter { $0.box.minY > 90 }, refused.filter { $0.box.minY > 90 })
            XCTAssertGreaterThan(before.count, 4)
            XCTAssertEqual(after.map(\.text), before.map(\.text), Worlds[id].name)
            for (a, b) in zip(before, after) { XCTAssertEqual(a.box.minY, b.box.minY, accuracy: 1.5, "\(Worlds[id].name): “\(a.text)” moved") }
        }
        XCTAssertEqual(icons.requests, asked, "One request for each change, in every world")
    }

    /// Where things land on the screens that matter most, in three very different worlds.
    func testLayoutOfOtherScreens() async throws {
        let settings = AppSettings(store: store()), model = try AppModel(settings: settings, icons: nil)
        let card = folder.appendingPathComponent("EOS_DIGITAL")
        try TestCard.make(at: card, count: 60, photos: [TestCard.photo(width: 1200, height: 800), TestCard.photo(width: 800, height: 1200, seed: 2)])
        model.card.open(folder: card, remember: false)
        let isReady = await wait(20) { model.card.state == .ready(name: "EOS_DIGITAL") }
        XCTAssertTrue(isReady)
        let source = try XCTUnwrap(model.card.source), items = Array(model.card.items.prefix(12))

        // Swiping to another card moves the whole gallery there.
        let swiped = try show(WorldGallery(isPresented: .constant(true), startAt: .aurora).environment(model).environment(\.savesPower, true))
        await pause(1)
        func pager(_ view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.contentSize.width > scroll.bounds.width * 5, scroll.bounds.height > 200 { return scroll }
            return view.subviews.lazy.compactMap(pager).first
        }
        let scroll = try XCTUnwrap(pager(swiped))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + scroll.bounds.width, y: scroll.contentOffset.y), animated: true)
        await pause(1.5)
        let after = try read(swiped).map { $0.text.lowercased() }.joined(separator: " | ")
        XCTAssert(after.contains("warm inside"), "One swipe from Aurora is Rainy Midnight: \(after)")
        swiped.isHidden = true

        for id in [WorldID.dark, .neoBrutalism, .aurora, .y2kCyber] {
            settings.world = id
            let screens: [(String, AnyView)] = [
                ("browser", AnyView(ZStack { WorldBackdrop(); ExploreView() })), ("gallery", AnyView(WorldGallery(isPresented: .constant(true), startAt: id))), ("welcome", AnyView(WelcomeView())),
                ("import", AnyView(ImportSheet(items: items, origin: { _ in .card }) {})), ("convert", AnyView(ConvertSheet(items: items, source: source, origin: { _ in .card }) {})),
                ("viewer", AnyView(MediaViewer(items: items, startAt: items[3].id, source: source, isCard: true, onImport: { _ in }, onConvert: { _ in }))), ("about", AnyView(AboutView())),
            ]
            for (name, view) in screens {
                let window = try show(view.environment(model).environment(\.worldID, id).environment(\.savesPower, true))
                await pause(1)
                let lines = try read(window), all = lines.map { $0.text.lowercased() }.joined(separator: " | ")
                if name == "gallery" { XCTAssert(all.contains(Worlds[id].tagline.lowercased().prefix(9)), "The gallery opens on the current world, not another: \(all)") }
                if name == "browser" { XCTAssert(all.contains("eos_digital") || all.contains("eos digital"), "The card's name fits on one line: \(all)") }
                print("NOTE screen \(Worlds[id].name) \(name) | " + lines.map { "\(Int($0.box.minX)),\(Int($0.box.minY)) \(Int($0.box.width))x\(Int($0.box.height)) \($0.text)" }.joined(separator: " | "))
                window.isHidden = true
                window.rootViewController = nil
                windows.removeAll { $0 === window }
            }
        }
    }

    func testVideoPlaysPausesAndScrubs() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "h264_aac", withExtension: "mp4"))
        let target = folder.appendingPathComponent("MVI_0001.MP4")
        try FileManager.default.copyItem(at: file, to: target)
        let source = try FolderSource(root: folder)
        var items: [MediaItem] = []
        _ = try source.scan { items += $0 }
        let playback = VideoPlayback()
        await playback.play(try XCTUnwrap(items.first), from: source)
        XCTAssertNil(playback.error)
        XCTAssertEqual(playback.duration, 2, accuracy: 0.2)
        let isMoving = await wait(10) { playback.seconds > 0.2 }
        XCTAssertTrue(isMoving, "The position follows the video")
        playback.toggle()
        let isPaused = await wait(3) { !playback.isPlaying }
        XCTAssertTrue(isPaused)
        for t in stride(from: 0.0, through: 1.5, by: 0.1) { playback.seek(to: t) }
        XCTAssertEqual(playback.seconds, 1.5, accuracy: 0.001, "The thumb stays under the finger")
        await pause(0.8)
        XCTAssertEqual(playback.player?.currentTime().seconds ?? 0, 1.5, accuracy: 0.12, "Only the last of many quick seeks matters")
        playback.seek(to: 99)
        XCTAssertLessThanOrEqual(playback.seconds, playback.duration)
        playback.stop()
        XCTAssertNil(playback.player)
    }

    // MARK: Cost

    func testWhatWorldsCost() async throws {
        let settings = AppSettings(store: store(["hasSeenWelcome": true])), model = try AppModel(settings: settings, icons: nil)
        let window = try show(RootView(showsOpening: false).environment(model)), size = window.bounds.size
        await pause(1)
        var times: [(String, Double)] = []
        for world in Worlds.all {
            SceneShelf.clear()
            let start = CACurrentMediaTime()
            _ = await SceneShelf.draw(.init(world: world.id, width: Int(size.width), height: Int(size.height), whole: false))
            times.append((world.name, (CACurrentMediaTime() - start) * 1000))
        }
        times.sort { $0.1 > $1.1 }
        print("BENCH drawing a world | " + times.prefix(4).map { String(format: "%@ %.0f ms", $0.0, $0.1) }.joined(separator: ", ") + String(format: ", typical %.0f ms, off the main thread", times[11].1))

        for id in [WorldID.dark, .aurora, .neonRiot, .kawaii] {
            settings.world = id
            await pause(1.2)
            for round in ["first visit", "again"] {
                let frames = GalleryBenchmark.FrameWatch()
                frames.start()
                for tab in [AppTab.settings, .transfers, .library, .explore] {
                    model.tab = tab
                    await pause(Worlds[id].change.seconds + 0.25)
                }
                frames.stop()
                print(String(format: "BENCH tab changes in %@, %@ | %d frames, %d late, worst %.0f ms", Worlds[id].name, round, frames.gaps.count, frames.late(), frames.worst))
            }
        }
        for id in [WorldID.deepSpace, .mediterranean, .dark] {
            let frames = GalleryBenchmark.FrameWatch(), start = CACurrentMediaTime()
            frames.start()
            model.worlds.travel(to: id)
            _ = await wait(8) { !model.worlds.isTravelling }
            frames.stop()
            print(String(format: "BENCH travelling to %@ | %.0f ms in all, longest freeze %.0f ms", Worlds[id].name, (CACurrentMediaTime() - start) * 1000, frames.worst))
        }
        print(String(format: "BENCH memory in RootView | %.0f MB", TestCard.memoryMB))
    }
}
