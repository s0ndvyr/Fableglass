import SwiftUI
import XCTest
import CameraCore
@testable import Fableglass

@MainActor
final class ThumbnailTests: XCTestCase {
    private var folder: URL!
    private var card: URL { folder.appendingPathComponent("EOS_DIGITAL") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ThumbnailTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func open(_ count: Int, _ photos: [Data]) throws -> (FolderSource, [MediaItem]) {
        try TestCard.make(at: card, count: count, photos: photos)
        return try list()
    }
    private func list() throws -> (FolderSource, [MediaItem]) {
        let source = try FolderSource(root: card)
        var items: [MediaItem] = []
        _ = try source.scan { items += $0 }
        return (source, items)
    }
    private func store(_ name: String = "cache") -> ThumbnailStore { ThumbnailStore(folder: folder.appendingPathComponent(name)) }

    func testQuickPreviewComesFirstThenSharp() async throws {
        let (source, items) = try open(1, [TestCard.photo(width: 3000, height: 2000, orientation: 6)])
        var quick: Thumbnail?
        let sharp = await store().thumbnail(for: items[0], from: source) { quick = $0 }
        let preview = try XCTUnwrap(quick, "The photo's built-in preview should be shown first")
        XCTAssertTrue(preview.isQuick)
        XCTAssertLessThan(preview.image.size.width, preview.image.size.height, "Turned upright, like the photo")
        let final = try XCTUnwrap(sharp)
        XCTAssertFalse(final.isQuick)
        XCTAssertGreaterThan(final.image.size.height, preview.image.size.height)
        XCTAssertEqual(final.facts.width, 3000)
        XCTAssertEqual(preview.image.size.width / preview.image.size.height, final.image.size.width / final.image.size.height, accuracy: 0.03,
                       "Same shape, so nothing jumps when the sharp one replaces it")
    }

    func testCacheSurvivesRelaunchAndNoticesChanges() async throws {
        let (source, items) = try open(1, [TestCard.photo(width: 1500, height: 1000)])
        let first = store()
        XCTAssertNil(first.cached(items[0]))
        _ = await first.thumbnail(for: items[0], from: source)
        XCTAssertNotNil(first.cached(items[0]), "Available at once when scrolling back")

        // A new store stands in for the next launch. The photo is gone, so only the cache can answer.
        let url = source.url(for: items[0])
        let data = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        let relaunched = await store().thumbnail(for: items[0], from: source)
        XCTAssertNotNil(relaunched)

        // Same name, different photo.
        try (try TestCard.photo(width: 1000, height: 1500, seed: 9)).write(to: url)
        let (_, changed) = try list()
        XCTAssertNotEqual(changed[0].id, items[0].id)
        let updated = await store().thumbnail(for: changed[0], from: source)
        XCTAssertEqual(updated?.facts.height, 1500, "Must not show the old picture")
        XCTAssertNotEqual(data.count, 0)
    }

    func testManyRequestsForOnePhotoAgree() async throws {
        let (source, items) = try open(1, [TestCard.photo(width: 1500, height: 1000)])
        let store = store(), item = items[0]
        let results = await withTaskGroup(of: Thumbnail?.self) { group in
            for _ in 0..<40 { group.addTask { await store.thumbnail(for: item, from: source) } }
            return await group.reduce(into: [Thumbnail?]()) { $0.append($1) }
        }
        XCTAssertEqual(results.compactMap { $0 }.count, 40)
        XCTAssertLessThanOrEqual(Set(results.compactMap { $0.map(ObjectIdentifier.init) }).count, 2, "Shared, not made 40 times")
    }

    func testDamagedAndMissingFilesFinishWithoutAPicture() async throws {
        let (source, items) = try open(2, [TestCard.photo(width: 900, height: 600)])
        try Data(repeating: 1, count: 5000).write(to: source.url(for: items[0]))
        try FileManager.default.removeItem(at: source.url(for: items[1]))
        let store = store()
        for item in items {
            let result = await store.thumbnail(for: item, from: source)
            XCTAssertNil(result)
        }
    }

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(nanoseconds: 20_000_000) }
        return done()
    }

    /// Moving the folder away stands in for pulling the card.
    func testUnplugIsNoticedAndTheCardComesBackByItself() async throws {
        try TestCard.make(at: card, count: 30, photos: [TestCard.photo(width: 900, height: 600)])
        defer { FolderBookmark.clear() }
        let manager = CardManager()
        manager.open(folder: card)
        let opened = await wait(10) { manager.state == .ready(name: "EOS_DIGITAL") }
        XCTAssertTrue(opened)
        XCTAssertEqual(manager.items.count, 30)
        XCTAssertGreaterThan(manager.totalBytes, 0)

        let away = folder.appendingPathComponent("away")
        try FileManager.default.moveItem(at: card, to: away)
        let noticed = await wait(8) { manager.state == .disconnected(name: "EOS_DIGITAL") }
        XCTAssertTrue(noticed)
        XCTAssertTrue(manager.items.isEmpty)
        XCTAssertThrowsError(try manager.locate(MediaItem(relativePath: "a.jpg", byteCount: 1, created: nil, modified: nil, format: .jpeg)))

        try FileManager.default.moveItem(at: away, to: card)
        let returned = await wait(12) { manager.state == .ready(name: "EOS_DIGITAL") }
        XCTAssertTrue(returned)
        XCTAssertEqual(manager.items.count, 30)
        manager.eject()
        XCTAssertEqual(manager.state, .noCard)
    }

    func testMissingFolderShowsAProblem() async throws {
        let manager = CardManager()
        manager.open(folder: folder.appendingPathComponent("nothing"), remember: false)
        let failed = await wait(5) { if case .problem = manager.state { return true } else { return false } }
        XCTAssertTrue(failed, "It must not stay on “Reading the card”")
    }

    private func pictures(in view: UIView) -> [PictureView] {
        (view as? PictureView).map { [$0] } ?? view.subviews.flatMap(pictures)
    }

    /// Checks the gallery as laid out on screen, in both layouts.
    func testGalleryLayoutAndScrollingBack() async throws {
        try TestCard.make(at: card, count: 200, photos: [TestCard.photo(width: 1200, height: 800), TestCard.photo(width: 800, height: 1200, seed: 2)])
        let model = try AppModel()
        await model.thumbnails.clear()
        let usedList = model.settings.usesList, order = model.settings.sort
        defer { model.settings.usesList = usedList; model.settings.sort = order }
        model.settings.usesList = false
        model.settings.sort = .newest
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ExploreView().environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        model.card.open(folder: card, remember: false)
        func onScreen() -> [PictureView] {
            pictures(in: window).filter { $0.window != nil && window.bounds.intersects($0.convert($0.bounds, to: window)) }
        }
        let filled = await wait(15) { onScreen().count >= 9 && onScreen().allSatisfy { $0.image != nil } }
        XCTAssertTrue(filled, "Every cell on screen has a picture")
        let sizes = onScreen().map(\.bounds.size)
        for size in sizes {
            XCTAssertEqual(size.width, size.height, accuracy: 1, "Grid cells are square, whatever the photo's shape")
            XCTAssertEqual(size.width, sizes[0].width, accuracy: 1)
            XCTAssertGreaterThan(size.width, 100)
        }
        print("BENCH layout | \(onScreen().count) cells on screen, \(Int(sizes[0].width)) pt each")

        // Away and back: no blank cells, even for one frame.
        func scrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height * 2 { return scroll }
            return view.subviews.lazy.compactMap(scrollView).first
        }
        let scroll = try XCTUnwrap(scrollView(in: window)), top = scroll.contentOffset
        scroll.contentOffset.y = scroll.contentSize.height * 0.7
        try await Task.sleep(nanoseconds: 1_500_000_000)
        scroll.contentOffset = top
        window.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(onScreen().allSatisfy { $0.image != nil }, "Scrolling back shows pictures straight away")

        // Touches must reach the cell, not stop at the picture.
        let cell = try XCTUnwrap(onScreen().first)
        XCTAssertFalse(window.hitTest(cell.convert(CGPoint(x: 50, y: 50), to: window), with: nil) is PictureView)

        model.settings.usesList = true
        let listed = await wait(5) { !onScreen().isEmpty && onScreen().allSatisfy { abs($0.bounds.width - 60) < 1 && abs($0.bounds.height - 60) < 1 && $0.image != nil } }
        XCTAssertTrue(listed, "List rows use 60-point pictures")
    }

    /// The icon has to be in the built app, not just in the project folder.
    func testAppIconIsInTheApp() throws {
        let icons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primary["CFBundleIconName"] as? String, "AppIcon")
        let files = try XCTUnwrap(primary["CFBundleIconFiles"] as? [String])
        let icon = try XCTUnwrap(UIImage(named: try XCTUnwrap(files.last)))
        XCTAssertEqual(icon.size.width, icon.size.height)
        print("BENCH icon | \(files), \(Int(icon.size.width * icon.scale)) px, version \(SettingsView.version)")
        XCTAssertEqual(SettingsView.version, "2.3")
    }
}
