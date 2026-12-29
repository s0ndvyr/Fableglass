import Foundation
import Observation
import UIKit
import CameraCore

/// Creates and connects the app's parts.
@MainActor
@Observable
final class AppModel {
    let card = CardManager()
    let transfers: TransferModel
    let settings: AppSettings
    /// Appearance only. Nothing below depends on it.
    let worlds: WorldKeeper
    var tab = AppTab.explore
    private(set) var library: [LibraryEntry] = []
    /// Ledger keys of files imported before, for marking and filtering.
    private(set) var importedKeys: Set<String> = []

    @ObservationIgnored let thumbnails: ThumbnailStore
    @ObservationIgnored let libraryStore: LibraryStore
    @ObservationIgnored let librarySource: LibrarySource
    @ObservationIgnored private let ledger: ImportLedger
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    /// The model of the app as iOS started it, so that tests can check the real thing.
    private(set) static weak var running: AppModel?

    convenience init() throws {
        try self.init(settings: AppSettings(), icons: SystemIcons())
        Self.running = self
    }

    init(settings: AppSettings, icons: IconChanging?) throws {
        self.settings = settings
        worlds = WorldKeeper(settings: settings, icons: icons)
        try AppFolders.prepare()
        thumbnails = ThumbnailStore(folder: AppFolders.thumbnails)
        libraryStore = try LibraryStore(root: AppFolders.library, indexURL: AppFolders.support.appending(path: "library.json"))
        librarySource = LibrarySource(root: AppFolders.library)
        ledger = ImportLedger(url: AppFolders.support.appending(path: "imported.json"))
        let card = self.card
        let worker = ImportWorker(library: libraryStore, ledger: ledger) { item in try await MainActor.run { try card.locate(item) } }
        transfers = TransferModel(queue: TransferQueue(worker: worker, storeURL: AppFolders.support.appending(path: "transfers.json")))

        card.onReady = { [weak self] in self?.transfers.cardBecameReady() }
        transfers.onFinished = { [weak self] in self?.reloadSoon() }
        transfers.onPause = { [weak self] in Task { await self?.card.checkPresence() } }
    }

    /// Called at launch and whenever the app returns to the foreground.
    func activate() async {
        transfers.endBackground()
        try? await libraryStore.reconcile()
        await reload()
        if settings.detectsCards { await card.startDetecting() }
        if !card.isAvailable { await card.reopenLastFolder() }
    }

    func reload() async {
        let (entries, keys) = (await libraryStore.all(), await ledger.allKeys())
        // Assigning redraws the gallery, so only do it for a real change.
        if entries != library { library = entries }
        if keys != importedKeys { importedKeys = keys }
    }

    /// During an import files finish many times a second. Once is enough.
    private func reloadSoon() {
        guard reloadTask == nil else { return }
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.reloadTask = nil
            await self?.reload()
        }
    }

    func wasImported(_ item: MediaItem) -> Bool { importedKeys.contains(ImportLedger.key(item)) }

    func importedCount(_ items: [MediaItem], in destination: SaveDestination) async -> Int {
        var count = 0
        for item in items where await ledger.contains(item, in: destination) { count += 1 }
        return count
    }

    func deleteFromLibrary(_ ids: Set<UUID>) async throws {
        let removed = try await libraryStore.delete(ids)
        // Deleting a file means it may be imported again without a warning.
        for entry in removed {
            if let source = entry.source, !entry.isConverted { try? await ledger.forget(source, in: .library) }
        }
        await reload()
    }

    func forgetImportHistory() async {
        try? await ledger.reset()
        await reload()
    }

    var freeSpace: Int64? { VerifiedCopier.systemFreeSpace(AppFolders.library) }
}
