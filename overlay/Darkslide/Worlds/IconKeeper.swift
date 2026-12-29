import Observation
import OSLog
import UIKit
import WorldKit

/// The part of UIApplication that changes the Home Screen icon.
@MainActor
protocol IconChanging: AnyObject {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ name: String?) async throws
}

/// The real thing, looked up each time it's needed.
///
/// SwiftUI creates the app's model before iOS has created UIApplication. Until then
/// `UIApplication.shared` is an empty reference, and one kept from that moment stays empty:
/// it says that icons can't be changed, and ignores every request. Version 2.0 did that.
@MainActor
final class SystemIcons: IconChanging {
    var supportsAlternateIcons: Bool { UIApplication.shared.supportsAlternateIcons }
    var alternateIconName: String? { UIApplication.shared.alternateIconName }
    func setAlternateIconName(_ name: String?) async throws { try await UIApplication.shared.setAlternateIconName(name) }
}

/// Keeps the Home Screen icon in step with the chosen world.
///
/// iOS is the only one who knows which icon is really showing, and it may refuse a
/// change, so nothing here assumes that a request worked. The wanted icon is compared
/// with the real one when the world changes, when the app opens, and when it is
/// returned to. A request is only made when the two differ, because iOS shows an
/// alert for every one.
@MainActor
@Observable
final class IconKeeper {
    enum Status: Equatable {
        /// The Home Screen shows the right icon.
        case matching
        /// A change is on its way, or is waiting for the app to be in front.
        case waiting
        /// The setting is off, so the icon is left as it is.
        case off
        /// This device doesn't let apps change their icon.
        case unsupported
        /// This build has no icon for the world. Only a packaging mistake can cause it.
        case missing
        /// iOS refused. The code goes into the compatibility report.
        case refused(busy: Bool, code: String)
    }

    /// Timings, shortened in tests.
    struct Pace {
        /// Lets a quick series of choices finish, so that only the last one asks for an icon.
        var settle = 0.6
        /// How long to wait before each further attempt when iOS is busy.
        var retries = [1.0, 3.0]
        /// How long to wait for the app to be in front.
        var front = 6.0
        /// iOS normally answers when its alert is closed. After this long, look for ourselves.
        var answer = 45.0
    }

    private(set) var status = Status.waiting
    /// The world whose icon is on the Home Screen now.
    private(set) var shown = WorldID.dark

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let icons: IconChanging?
    @ObservationIgnored private let available: Set<String>
    @ObservationIgnored private let world: @MainActor () -> WorldID
    @ObservationIgnored private let isInFront: @MainActor () -> Bool
    @ObservationIgnored private let pace: Pace
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var hasNewWish = false

    init(settings: AppSettings, icons: IconChanging?, available: Set<String>? = nil, pace: Pace = Pace(),
         isInFront: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }, world: @escaping @MainActor () -> WorldID) {
        (self.settings, self.icons, self.available, self.pace, self.isInFront, self.world) = (settings, icons, available ?? Self.packaged, pace, isInFront, world)
        // Too early to ask iOS anything. The first look is when the app has opened.
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "icon")

    /// The icons Xcode packaged. Asking iOS for any other name can make it refuse valid ones afterwards.
    static let packaged: Set<String> = {
        let info = Bundle.main.infoDictionary ?? [:]
        return ["CFBundleIcons", "CFBundleIcons~ipad"].reduce(into: []) { names, key in
            names.formUnion(((info[key] as? [String: Any])?["CFBundleAlternateIcons"] as? [String: Any] ?? [:]).keys)
        }
    }()

    /// The world whose icon should be showing, or nil when the icon is to be left alone.
    ///
    /// Following the iPhone's appearance uses the Light icon, which has a dark version
    /// that iOS shows by itself. Changing icons at sunset would bring up an alert.
    var wanted: WorldID? {
        // While a first world is being chosen, iOS's alert would interrupt every tap.
        guard settings.iconFollowsWorld, settings.hasSeenWelcome else { return nil }
        return settings.matchesPhone ? .light : world()
    }

    // MARK: When to check

    /// The world or the setting has changed, or the person has asked for another try.
    func follow() {
        look()
        guard needed != nil else { return }
        status = .waiting
        hasNewWish = true
        guard work == nil else { return }
        work = Task {
            while hasNewWish {
                hasNewWish = false
                await pause(pace.settle)
            }
            await change()
            work = nil
            // Chosen while iOS was still answering.
            if hasNewWish { hasNewWish = false; follow() }
        }
    }

    /// The app has come to the front. iOS's own alert also causes this, so a refusal is
    /// only tried again after a real visit elsewhere. Otherwise one refusal could lead to the next.
    func appeared(afterBackground: Bool) {
        look()
        if afterBackground || status == .waiting { follow() }
    }

    func finish() async { while let work { await work.value } }

    // MARK: Changing

    /// The icon to ask for, or nil when there's nothing to do.
    private var needed: String? {
        guard let icons, icons.supportsAlternateIcons, let wanted, wanted != WorldID(iconName: icons.alternateIconName), available.contains(wanted.iconName) else { return nil }
        return wanted.iconName
    }

    /// Reads the real situation, without changing anything.
    func look() {
        let real = WorldID(iconName: icons?.alternateIconName), next: Status
        if real != shown { shown = real }
        if icons?.supportsAlternateIcons != true { next = .unsupported }
        else if let wanted {
            if wanted == real { next = .matching }
            else if !available.contains(wanted.iconName) { next = .missing }
            else if case .refused = status { next = status }
            else { next = .waiting }
        } else { next = .off }
        if next != status { status = next }
    }

    private func change() async {
        guard let icons else { return }
        var tries = 0
        while let name = needed {
            var waited = 0.0
            while !isInFront(), waited < pace.front { await pause(0.25); waited += 0.25 }
            // Still waiting, so the next return to the app picks it up.
            guard isInFront() else { return }
            guard needed == name else { continue }

            let problem = await ask(icons, for: name)
            Self.log.notice("[icon] asked for \(name, privacy: .public), iOS answered \(problem.map { "\($0.domain) \($0.code) \($0.localizedDescription)" } ?? "yes", privacy: .public), showing \(icons.alternateIconName ?? "main", privacy: .public)")
            // Another world, or the setting turned off, while iOS was asking.
            guard needed == name else { tries = 0; continue }
            let isBusy = problem.map(Self.isBusy) ?? false
            if isBusy, tries < pace.retries.count {
                await pause(pace.retries[tries])
                tries += 1
                continue
            }
            status = .refused(busy: isBusy, code: problem.map { "\($0.domain) \($0.code)" } ?? "no change")
            return
        }
        // Clears an earlier refusal, and records what is showing now.
        status = .waiting
        look()
    }

    /// Makes one request. Gives up waiting for the answer eventually, and the caller then checks the icon itself.
    private func ask(_ icons: IconChanging, for name: String) async -> NSError? {
        await withCheckedContinuation { done in
            var isAnswered = false
            func answer(_ error: NSError?) {
                guard !isAnswered else { return }
                isAnswered = true
                done.resume(returning: error)
            }
            let limit = Task { await pause(pace.answer); answer(nil) }
            Task {
                do { try await icons.setAlternateIconName(name); answer(nil) } catch { answer(error as NSError) }
                limit.cancel()
            }
        }
    }

    /// "Resource temporarily unavailable", which iOS 26.1 and later sometimes gives until the iPhone is restarted.
    private static func isBusy(_ error: NSError) -> Bool { error.domain == NSPOSIXErrorDomain && error.code == Int(EAGAIN) }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    // MARK: Words

    var title: String {
        switch status {
        case .matching, .off, .unsupported: return "\(Worlds[shown].name) is on your Home Screen"
        case .waiting: return "Changing to \(Worlds[wanted ?? shown].name)"
        case .missing, .refused: return "Still showing \(Worlds[shown].name)"
        }
    }

    var detail: String {
        switch status {
        case .matching: return "It matches your world"
        case .waiting: return "iOS confirms it with a message"
        case .off: return "It stays this way until you turn this on"
        case .unsupported: return "This device doesn't let apps change their icon"
        case .missing: return "This build has no icon for \(Worlds[wanted ?? shown].name)"
        case .refused(busy: true, _): return "iOS isn't accepting icon changes at the moment. Restarting the iPhone usually clears this."
        case .refused(busy: false, _): return "iOS didn't accept the change. Your world is set either way."
        }
    }

    var canRetry: Bool { if case .refused = status { return true } else { return false } }

    /// For the compatibility report.
    var report: String {
        var text = "Wanted: \(wanted?.iconName ?? "left alone"). Showing: \(icons?.alternateIconName ?? "main icon"). \(available.count) icons packaged."
        if case .refused(_, let code) = status { text += " iOS answered \(code)." }
        return text
    }
}
