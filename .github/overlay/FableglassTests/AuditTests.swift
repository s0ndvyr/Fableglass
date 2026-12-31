import AVFoundation
import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers
import WorldKit
import XCTest
import CameraCore
@testable import Fableglass

/// Faults found in the 2.3 audit. Up to the last section, these also build with 2.2 build 7, and were run on it to prove each fault.
@MainActor
final class AuditTests: XCTestCase {
    /// A card that takes its time, and counts how often its files are opened.
    private final class SlowSource: MediaSource, @unchecked Sendable {
        let base: MediaSource
        private let lock = NSLock()
        private var delays: [Double]
        private var count = 0
        var opened: Int { lock.withLock { count } }
        init(_ base: MediaSource, delays: [Double] = []) { (self.base, self.delays) = (base, delays) }
        func open(_ item: MediaItem) async throws -> FileAccess {
            let delay = lock.withLock { () -> Double in count += 1; return delays.isEmpty ? 0 : delays.removeFirst() }
            // A reader doesn't stop because someone lost interest.
            if delay > 0 { await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done.resume() } } }
            return try await base.open(item)
        }
        func byteSource(for item: MediaItem) throws -> ByteSource { try base.byteSource(for: item) }
    }

    /// Changes the Home Screen but goes on reporting the old icon, as seen on an iPhone with build 7.
    private final class LateIcons: IconChanging {
        var supportsAlternateIcons = true
        var alternateIconName: String?
        var homeScreen: String?
        private(set) var requests: [String?] = []
        var problem: NSError?
        func setAlternateIconName(_ name: String?) async throws {
            requests.append(name)
            homeScreen = name
            if let problem { throw problem }
        }
    }

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RecentPhotos.clear()
    }

    override func tearDown() async throws {
        RecentPhotos.clear()
        FolderBookmark.clear()
        try? FileManager.default.removeItem(at: folder)
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    private func wait(_ seconds: Double, _ isTrue: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if isTrue() { return true }; await pause(0.03) }
        return isTrue()
    }

    private func items(in url: URL) throws -> (FolderSource, [MediaItem]) {
        let source = try FolderSource(root: url)
        var found: [MediaItem] = []
        _ = try source.scan { found += $0 }
        return (source, found.sorted { $0.name < $1.name })
    }

    private func settings() -> AppSettings {
        let store = UserDefaults(suiteName: "audit-" + UUID().uuidString)!
        store.set(true, forKey: "hasSeenWelcome")
        return AppSettings(store: store)
    }

    // MARK: Icon

    /// The report that started 2.3: a warning about Y2K Cyber although it was on the Home Screen, and
    /// then silence about Dark although it wasn't.
    func testTheAppNeverClaimsAnIconThatIsNotThere() async {
        for problem in [nil, NSError(domain: NSPOSIXErrorDomain, code: 5)] {
            let icons = LateIcons(), settings = settings()
            icons.problem = problem
            let worlds = WorldKeeper(settings: settings, icons: icons)
            settings.world = .y2kCyber
            worlds.icon.follow()
            await worlds.icon.finish()
            XCTAssertEqual(icons.homeScreen, "AppIcon-y2kCyber")
            XCTAssertFalse(worlds.icon.problem?.contains("still Dark") == true, "It says: \(worlds.icon.problem ?? "")")
            settings.world = .dark
            worlds.icon.follow()
            await worlds.icon.finish()
            XCTAssertEqual(WorldID(iconName: icons.homeScreen), .dark, "The app believed that Dark was showing, and didn't ask")
        }
    }

    /// A world chosen while another was still arriving was ignored.
    func testTheLastOfTwoQuickWorldsWins() async throws {
        let settings = settings(), worlds = WorldKeeper(settings: settings, icons: nil)
        worlds.travel(to: .aurora)
        await pause(0.05)
        worlds.travel(to: .kawaii)
        let arrived = await wait(8) { !worlds.isTravelling && worlds.current == .kawaii }
        XCTAssertTrue(arrived, "It ended in \(worlds.current)")
    }

    // MARK: Video

    private func video() throws -> (FolderSource, MediaItem) {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "h264_aac", withExtension: "mp4"))
        try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent("MVI_0001.MP4"))
        let (source, found) = try items(in: folder)
        return (source, try XCTUnwrap(found.first))
    }

    /// Closing the viewer before a video had opened let it start afterwards, with sound and no way to stop it.
    func testAVideoClosedWhileOpeningStaysClosed() async throws {
        let (base, item) = try video(), source = SlowSource(base, delays: [0.4]), playback = VideoPlayback()
        let opening = Task { await playback.play(item, from: source) }
        await pause(0.1)
        playback.stop()
        await opening.value
        await pause(0.3)
        XCTAssertNil(playback.player, "It is playing although nobody can see it")
        XCTAssertFalse(playback.isLoading)
        // It can still be opened again.
        await playback.play(item, from: source)
        XCTAssertNotNil(playback.player)
        playback.stop()
    }

    func testAPulledCardWhileAVideoOpensIsReported() async throws {
        let (base, item) = try video(), source = SlowSource(base, delays: [0.4]), playback = VideoPlayback()
        let opening = Task { await playback.play(item, from: source) }
        await pause(0.1)
        playback.fail(.cardDisconnected)
        await opening.value
        XCTAssertEqual(playback.error, .cardDisconnected)
        XCTAssertNil(playback.player)
    }

    /// Damaged recordings were read from the card again each time they scrolled past.
    func testADamagedVideoIsReadOnlyOnceForItsThumbnail() async throws {
        try Data((0..<60_000).map { UInt8(truncatingIfNeeded: $0 * 31) }).write(to: folder.appendingPathComponent("MVI_0002.MP4"))
        let (base, found) = try items(in: folder), source = SlowSource(base), item = try XCTUnwrap(found.first)
        let store = ThumbnailStore(folder: folder.appendingPathComponent("thumbs"))
        for _ in 0..<4 { let made = await store.thumbnail(for: item, from: source); XCTAssertNil(made) }
        XCTAssertEqual(source.opened, 1)
    }

    // MARK: Card

    /// A card closed in the app opened itself again whenever the app came back to the front.
    func testAClosedCardStaysClosedUntilItComesBack() async throws {
        let root = folder.appendingPathComponent("CARD"), picture = try TestCard.photo(width: 600, height: 400)
        try TestCard.make(at: root, count: 3, photos: [picture])
        let card = CardManager()
        card.open(folder: root)
        let isReady = await wait(10) { card.state == .ready(name: "CARD") }
        XCTAssertTrue(isReady)
        card.eject()
        XCTAssertEqual(card.state, .noCard)
        for _ in 0..<2 { await card.reopenLastFolder(); await pause(0.2) }
        XCTAssertEqual(card.state, .noCard, "Closed means closed")

        // Taken out and put back in, it is wanted again. Deleted rather than moved, because the
        // app's bookmark would follow a moved folder, which a card taken out can't be.
        try FileManager.default.removeItem(at: root)
        await card.reopenLastFolder()
        XCTAssertEqual(card.state, .noCard)
        try TestCard.make(at: root, count: 3, photos: [picture])
        await card.reopenLastFolder()
        let isBack = await wait(10) { card.state == .ready(name: "CARD") }
        XCTAssertTrue(isBack)
        card.eject()
    }

    // MARK: Photos

    private func photo() throws -> (FolderSource, MediaItem) {
        try TestCard.photo(width: 3000, height: 2000).write(to: folder.appendingPathComponent("IMG_0001.JPG"))
        let (source, found) = try items(in: folder)
        return (source, try XCTUnwrap(found.first))
    }

    /// A picture that finished loading after its page had gone stayed in memory.
    func testAPageThatHasGoneKeepsNoPicture() async throws {
        let (base, item) = try photo(), loader = PhotoLoader(), source = SlowSource(base, delays: [0.3])
        let loading = Task { await loader.load(item, source) }
        await pause(0.1)
        loader.unload()
        await loading.value
        XCTAssertNil(loader.image)
        XCTAssertFalse(loader.isBusy)

        // Closed in the same moment as a full-size load was asked for.
        await loader.load(item, source)
        loader.loadFull(item, source)
        loader.unload()
        await pause(0.8)
        XCTAssertNil(loader.image)
        XCTAssertFalse(loader.isBusy)
    }

    /// An abandoned full-size load could let another start on top of the one that replaced it.
    func testAnAbandonedLoadDoesNotDisturbTheNext() async throws {
        let (base, item) = try photo(), loader = PhotoLoader(), source = SlowSource(base, delays: [0, 0.2, 1.2])
        await loader.load(item, source)
        XCTAssertNotNil(loader.image)
        RecentPhotos.clear()
        loader.loadFull(item, source)
        await pause(0.05)
        loader.showRAW(false, item, source)
        await pause(0.7)
        XCTAssertTrue(loader.isBusy, "The second one is still working")
        loader.loadFull(item, source)
        await pause(0.1)
        XCTAssertEqual(source.opened, 3)
        let isDone = await wait(5) { !loader.isBusy }
        XCTAssertTrue(isDone)
    }

    // MARK: Converting and sharing

    /// Editors store the place a second time, as XMP. "Keep location" off has to remove both.
    func testNoCopyOfTheLocationIsLeft() throws {
        let picture = try XCTUnwrap(CGImageSourceCreateWithData(TestCard.photo(width: 900, height: 600) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let url = folder.appendingPathComponent("IMG_0001.JPG"), xmp = CGImageMetadataCreateMutable()
        for (path, value) in [("exif:GPSLatitude", "51,30.5N"), ("exif:GPSLongitude", "0,7.5W"), ("xmp:Label", "Keepsake")] {
            XCTAssertTrue(CGImageMetadataSetValueWithPath(xmp, nil, path as CFString, value as CFString), path)
        }
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(output, picture, xmp, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let (_, found) = try items(in: folder), item = try XCTUnwrap(found.first)

        func tags(_ settings: ImageConversionSettings) throws -> [String] {
            let target = folder.appendingPathComponent(UUID().uuidString + ".out")
            defer { try? FileManager.default.removeItem(at: target) }
            try ImageConverter.convert(item, at: url, to: target, settings: settings)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil))
            var names: [String] = []
            if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
                CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, _ in names.append(path as String); return true }
            }
            if (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] != nil { names.append("GPS dictionary") }
            let raw = try Data(contentsOf: target)
            if raw.range(of: Data("GPSLatitude".utf8)) != nil { names.append("GPSLatitude in the file") }
            return names
        }
        let kept = try tags(.init())
        XCTAssertTrue(kept.contains { $0.contains("GPS") }, "The test photo really has a location: \(kept)")
        for output in ImageConverter.availableOutputs {
            let without = try tags(.init(output: output, keepLocation: false))
            print("NOTE without location, \(output): \(without)")
            XCTAssertFalse(without.contains { $0.contains("GPS") }, "\(output): \(without)")
            let bare = try tags(.init(output: output, keepMetadata: false))
            XCTAssertFalse(bare.contains { $0.contains("GPS") || $0.contains("Label") }, "\(output), no details: \(bare)")
        }
    }

    /// Sharing a library file that had been deleted in the Files app opened an empty share sheet.
    func testSharingAMissingLibraryFileSaysSo() async {
        let item = MediaItem(relativePath: "2026-01-01/GONE.JPG", byteCount: 10, created: nil, modified: nil, format: .jpeg)
        do {
            _ = try await SharedFiles.prepare([item], from: LibrarySource(root: folder))
            XCTFail("There is nothing to share")
        } catch { XCTAssertEqual(error as? CameraError, .fileUnavailable("GONE.JPG")) }
    }

    // MARK: New in 2.3, so these don't build with build 7

    /// Thumbnails of RAW files other than CR3 kept the camera's whole preview: about 100 MB for each one on screen.
    func testPreviewsAreShrunkBeforeTheyAreDrawn() throws {
        let whole = CIImage(color: .init(red: 0.3, green: 0.5, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 6000, height: 4000))
        let small = ImageDecoder.fitted(whole, to: 480), drawn = try XCTUnwrap(ImageDecoder.context.createCGImage(small, from: small.extent))
        XCTAssertEqual([drawn.width, drawn.height], [480, 320])
        print(String(format: "BENCH RAW preview for a thumbnail | %.1f MB before, %.1f MB now", 6000.0 * 4000 * 4 / 1_048_576, Double(drawn.bytesPerRow * drawn.height) / 1_048_576))
        XCTAssertEqual(ImageDecoder.fitted(whole, to: nil).extent, whole.extent)
        XCTAssertEqual(ImageDecoder.fitted(small, to: 2000).extent, small.extent, "Never enlarged")
    }

    /// Only what will really be imported needs room, and deleting makes files importable again.
    func testImportedFilesAreCountedAndForgotten() async throws {
        let store = UserDefaults(suiteName: "audit-" + UUID().uuidString)!, model = try AppModel(settings: AppSettings(store: store), icons: nil)
        let root = folder.appendingPathComponent("CARD")
        try TestCard.make(at: root, count: 4, photos: [TestCard.photo(width: 640, height: 400)])
        model.card.open(folder: root, remember: false)
        let isReady = await wait(10) { model.card.state == .ready(name: "CARD") }
        XCTAssertTrue(isReady)
        // The app's library is shared by every test, so these need names of their own.
        let items = model.card.items, before = Set(model.library.map(\.id))
        await model.forgetImportHistory()
        model.transfers.add(items.prefix(3).map { TransferJob(item: $0, destination: .library, allowDuplicate: true) })
        let isDone = await wait(20) { model.transfers.snapshot.jobs.filter { $0.state == .completed }.count >= 3 }
        XCTAssertTrue(isDone)
        await model.reload()
        let found = await model.alreadyImported(items, in: .library)
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.bytes, items.prefix(3).reduce(0) { $0 + $1.byteCount })
        try await model.deleteFromLibrary(Set(model.library.map(\.id)).subtracting(before))
        let left = await model.alreadyImported(items, in: .library)
        XCTAssertEqual(left.count, 0)
        XCTAssertEqual(Set(model.library.map(\.id)), before)
        model.card.eject()
        // The list of transfers is shared with other tests too, and is remembered now.
        model.transfers.clearFinished()
        let isEmpty = await wait(5) { model.transfers.snapshot.jobs.isEmpty }
        XCTAssertTrue(isEmpty)
    }

    func testReportsNameTheBuild() {
        XCTAssertTrue(SettingsView.build.hasPrefix("build "), SettingsView.build)
        XCTAssertFalse(SettingsView.build.contains("?") || SettingsView.build.contains("$("), SettingsView.build)
    }
}
