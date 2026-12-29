import CoreImage
import SwiftUI
import CameraCore
import WorldKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.world) private var world
    @State private var cacheSize: Int64?
    @State private var dialog: WorldDialog?
    @State private var showsWorlds = false
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable { case compatibility, about; var id: String { rawValue } }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        @Bindable var settings = model.settings
        WorldScreen(title: "Settings", number: 4) { EmptyView() } content: {
            WorldSection(title: "World") {
                Button { Haptics.play(world.haptic); showsWorlds = true } label: {
                    HStack(spacing: 14) {
                        IconPicture(id: model.worlds.current, side: 62)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(world.name).worldText(.heading).ink()
                            Text(world.tagline).worldText(.small).ink(soft: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainPress())
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens all worlds")
                Button("Explore all \(WorldID.allCases.count) worlds") { showsWorlds = true }.buttonStyle(.main)
                WorldDivider()
                WorldToggle(title: "Match iPhone", detail: "Light by day, Dark by night, as set on your iPhone", isOn: Binding(get: { settings.matchesPhone }, set: { model.worlds.matchPhone($0) }))
                WorldDivider()
                WorldToggle(title: "Icon follows the world", detail: "Your Home Screen icon changes when your world does",
                            isOn: Binding(get: { settings.iconFollowsWorld }, set: { model.worlds.setIconFollows($0) }))
                HomeScreenIcon(keeper: model.worlds.icon)
                WorldDivider()
                WorldToggle(title: "Moving scenery", detail: "Always still with Reduce Motion or Low Power Mode", isOn: $settings.movesScenery)
            }
            WorldSection(title: "Importing") {
                Text("Save to").worldText(.body).ink()
                WorldChoices(options: SaveDestination.allCases.map { ($0, $0.title) }, selection: $settings.destination, isEven: true)
                WorldDivider()
                ActionRow(title: "Forget import history", symbol: "clock.arrow.circlepath", isDestructive: true) {
                    dialog = WorldDialog(title: "Forget which files were imported?", message: "No photos are deleted. Files on your card will count as new again.",
                                         actions: [.init(title: "Forget history", symbol: "trash", isDestructive: true) { Task { await model.forgetImportHistory() } }])
                }
                .disabled(model.importedKeys.isEmpty)
            }
            WorldSection(title: "Card", note: "iOS asks for permission to read from cameras and card readers. The app only reads from your card; it never changes, renames or deletes anything on it.") {
                WorldToggle(title: "Find cards automatically", isOn: $settings.detectsCards)
            }
            WorldSection(title: "Storage", note: "Thumbnails are kept under 250 MB, and made again as you browse.") {
                if let free = model.freeSpace { FactRow(title: "Free on iPhone", value: Format.bytes(free)) }
                FactRow(title: "App library", value: Format.bytes(model.library.reduce(0) { $0 + $1.item.byteCount }))
                FactRow(title: "Thumbnails", value: cacheSize.map(Format.bytes) ?? "…")
                WorldDivider()
                ActionRow(title: "Clear thumbnails", symbol: "photo.stack") {
                    Task { await model.thumbnails.clear(); cacheSize = await model.thumbnails.diskUsage() }
                }
                .disabled(cacheSize == 0)
            }
            WorldSection(title: "More") {
                ActionRow(title: "Check compatibility", detail: "Tests card access, RAW decoding and video with real files from your card", symbol: "checkmark.seal") { sheet = .compatibility }
                WorldDivider()
                ActionRow(title: "About \(Brand.name)", detail: "Version \(Self.version)", symbol: "circle.circle") { sheet = .about }
            }
        }
        .task { cacheSize = await model.thumbnails.diskUsage() }
        .onChange(of: settings.detectsCards) {
            if settings.detectsCards { Task { await model.card.startDetecting() } } else { model.card.stopDetecting() }
        }
        .fullScreenCover(isPresented: $showsWorlds) { WorldGallery(isPresented: $showsWorlds, startAt: model.worlds.current) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .compatibility: CompatibilityView()
            case .about: AboutView()
            }
        }
        .worldDialog($dialog)
    }
}

/// The icon that is really on the Home Screen, and whether it's the right one.
struct HomeScreenIcon: View {
    let keeper: IconKeeper
    @Environment(\.world) private var world

    var body: some View {
        HStack(spacing: 12) {
            IconPicture(id: keeper.shown, side: 44)
                .id(keeper.shown)
                .transition(.opacity)
            VStack(alignment: .leading, spacing: 2) {
                Text(keeper.title).worldText(.sub, strong: true).ink()
                Text(keeper.detail).worldText(.small).ink(soft: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            switch keeper.status {
            case .matching: Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(world.good.color).accessibilityHidden(true)
            case .waiting: WorldLoader(side: 28)
            case .refused: TextButton(title: "Try again") { keeper.follow() }
            case .missing: Image(systemName: "exclamationmark.triangle").font(.system(size: 14, weight: .bold)).foregroundStyle(world.warn.color).accessibilityHidden(true)
            case .off, .unsupported: EmptyView()
            }
        }
        .frame(minHeight: 48)
        .onAppear { keeper.look() }
        .animation(.easeOut(duration: 0.25), value: keeper.shown)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-screen-icon")
    }
}

/// Runs real operations on real files and reports what happened. This is how
/// hardware support gets confirmed, rather than assumed.
struct CompatibilityView: View {
    struct Result: Identifiable {
        let id = UUID()
        let name: String
        let passed: Bool?
        let detail: String
    }

    @Environment(AppModel.self) private var model
    @Environment(\.world) private var world
    @State private var results: [Result] = []
    @State private var isRunning = false

    var body: some View {
        WorldSheet(title: "Compatibility") {
            if !model.card.isAvailable, results.isEmpty {
                WorldPanel { Text("Connect a card with at least one JPEG, RAW and video file for the full set of checks.").worldText(.sub).ink() }
            }
            if isRunning { WorldPanel { HStack(spacing: 12) { WorldLoader(side: 44); Text("Checking").worldText(.body).ink() } } }
            if !results.isEmpty {
                WorldSection(title: "Results") {
                    ForEach(results) { result in
                        if result.id != results.first?.id { WorldDivider() }
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: result.passed.map { $0 ? "checkmark.circle.fill" : "xmark.circle.fill" } ?? "minus.circle")
                                .foregroundStyle((result.passed.map { $0 ? world.good : world.bad } ?? world.panelInkSoft).color)
                                .accessibilityLabel(result.passed.map { $0 ? "Passed" : "Failed" } ?? "Skipped")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.name).worldText(.body).ink()
                                Text(result.detail).worldText(.small).ink(soft: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if !isRunning { ShareLink("Share report", item: report).buttonStyle(.quietWide) }
            }
        } footer: {
            FooterBar { Button(results.isEmpty ? "Run checks" : "Run again") { run() }.buttonStyle(.main).disabled(isRunning) }
        }
    }

    private var report: String {
        "\(Brand.name) \(SettingsView.version), iOS \(UIDevice.current.systemVersion)\n" + results.map {
            "\($0.passed.map { $0 ? "PASS" : "FAIL" } ?? "SKIP")  \($0.name): \($0.detail)"
        }.joined(separator: "\n")
    }

    private func run() {
        isRunning = true
        results = []
        Task {
            await runChecks()
            isRunning = false
        }
    }

    private func runChecks() async {
        let models = CIRAWFilter.supportedCameraModels
        let listed = models.contains { $0.localizedCaseInsensitiveContains("R100") }
        results.append(Result(name: "Canon EOS R100 RAW", passed: listed,
                              detail: listed ? "Listed as supported by this iOS version" : "Not listed by this iOS version (\(models.count) cameras are)"))
        let icon = model.worlds.icon
        results.append(Result(name: "Home Screen icon", passed: icon.status == .matching ? true : icon.status == .off || icon.status == .unsupported ? nil : false, detail: icon.report))
        guard let source = model.card.source, model.card.isAvailable else {
            results.append(Result(name: "Card", passed: nil, detail: "No card connected"))
            return
        }
        results.append(Result(name: "Card", passed: true, detail: "\(model.card.wasDetected ? "Found automatically" : "Chosen as a folder"), \(model.card.items.count) files"))

        if let first = model.card.timing.first, let all = model.card.timing.all {
            results.append(Result(name: "Listing the card", passed: true,
                                  detail: String(format: "First photos after %.2f s, all %d after %.2f s", first, model.card.items.count, all)))
        }

        let items = MediaCollection.sorted(model.card.items, by: .newest)
        if let device = source as? CameraDeviceSource, let first = items.first {
            await check("Direct file access") {
                _ = try await device.directAccess(to: first)
                return "Available"
            }
        }
        await check("Read speed", items.max { $0.byteCount < $1.byteCount }) { item in
            let stream = try await source.byteSource(for: item).open()
            defer { stream.close() }
            let start = Date()
            var bytes = 0
            while bytes < 64 << 20, let data = try await stream.next() { bytes += data.count }
            return "\(Format.bytes(Int64(Double(bytes) / max(0.001, Date().timeIntervalSince(start))))) per second"
        }
        let photos = Array(items.filter { $0.format == .jpeg }.prefix(12))
        if !photos.isEmpty {
            await check("Thumbnail speed") {
                var start = Date()
                var previews = 0
                for photo in photos where await ThumbnailStore.makeQuick(photo, source) != nil { previews += 1 }
                let quick = Date().timeIntervalSince(start)
                start = Date()
                for photo in photos { _ = try await ThumbnailStore.make(photo, source) }
                let sharp = Date().timeIntervalSince(start)
                return String(format: "%d of %d photos had quick previews, taking %.2f s. Sharp versions took %.2f s", previews, photos.count, quick, sharp)
            }
        }
        await check("JPEG", items.first { $0.format == .jpeg }) { item in
            let access = try await source.open(item)
            let image = try await Task.detached { try ImageDecoder.image(at: access.url, format: item.format, maxPixel: nil) }.value
            return "\(item.name) decoded at \(image.cgImage.width) × \(image.cgImage.height)"
        }
        let raw = items.first { $0.format == .cr3 }
        await check("RAW built-in preview", raw) { item in
            let access = try await source.open(item)
            guard let image = try await Task.detached(operation: { try ImageDecoder.cameraPreview(at: access.url, format: .cr3, maxPixel: nil) }).value else {
                throw CameraError.unsupportedMedia("No preview found")
            }
            return "\(item.name), \(image.cgImage.width) × \(image.cgImage.height)"
        }
        await check("RAW decoding", raw) { item in
            let access = try await source.open(item)
            let image = try await Task.detached { try ImageDecoder.rawDecode(at: access.url, maxPixel: nil) }.value
            return "\(item.name) decoded at \(image.cgImage.width) × \(image.cgImage.height)"
        }
        await check("Video", items.first { $0.kind == .video }) { item in
            let access = try await source.open(item)
            let movie = try await Task.detached { try MovieFile(reader: FileReader(url: access.url)) }.value
            let info = try await VideoConverter.inspect(access.url)
            withExtendedLifetime(access) {}
            if let problem = info.problem { throw CameraError.unsupportedMedia(problem) }
            return "\(item.name), \(movie.videoCodec?.displayName ?? "?") \(movie.width) × \(movie.height), can be decoded"
        }
    }

    private func check(_ name: String, _ work: () async throws -> String) async {
        do {
            results.append(Result(name: name, passed: true, detail: try await work()))
        } catch {
            results.append(Result(name: name, passed: false, detail: CameraError.wrap(error).message))
        }
    }

    private func check(_ name: String, _ item: MediaItem?, _ work: (MediaItem) async throws -> String) async {
        guard let item else {
            results.append(Result(name: name, passed: nil, detail: "No matching file on this card"))
            return
        }
        await check(name) { try await work(item) }
    }
}
