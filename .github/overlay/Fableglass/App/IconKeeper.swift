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
/// iOS is the only one who knows which icon is showing, and it has two ways of saying so.
/// Neither can be believed straight away. A request can be answered with an error although
/// the icon changed, and `alternateIconName` can go on giving the previous icon for a while,
/// or until the app is started again.
///
/// Builds up to 2.2 (7) believed the first reading. Right after a change to Y2K Cyber it could
/// still say Dark, so they warned that nothing had changed. Choosing Dark next then looked
/// like nothing needed doing: the warning went away, no request was made, and Y2K Cyber stayed
/// on the Home Screen.
///
/// So a change only counts once iOS reports it, which is given a few seconds. If that never
/// happens the result is *in doubt*, and stays so until iOS reports something new. While in
/// doubt, the next choice always makes a request, even for the icon that iOS claims to be
/// showing already.
///
/// None of this is shown in the app. It can't see the Home Screen, so anything it said about the
/// icon could be wrong. What iOS answered goes to the system log and to `report`.
///
/// Requests go one at a time. Each belongs to a numbered choice, and what comes back for an
/// earlier one can't settle a later one.
@MainActor
final class IconKeeper {
    enum Status: Equatable {
        /// iOS reports the right icon.
        case matching
        /// A change is on its way, or is waiting for the app to be in front.
        case waiting
        /// A first world is still being chosen, so the icon is left as it is.
        case off
        /// This device doesn't let apps change their icon.
        case unsupported
        /// This build has no icon for the world. Only a packaging mistake can cause it.
        case missing
        /// iOS was asked, and never reported the new icon. The code goes into the compatibility report.
        case unconfirmed(busy: Bool, code: String)
    }

    /// Timings, shortened in tests.
    struct Pace {
        /// Lets a quick series of choices finish, so that only the last one asks for an icon.
        /// Short, because the icon belongs to the world and should arrive with it.
        var settle = 0.1
        /// Pauses between readings while iOS catches up with a change it has just made.
        var checks = [0.2, 0.4, 0.9, 1.5]
        /// How long to wait before each further attempt when iOS is busy.
        var retries = [1.0, 3.0]
        /// How long to wait for the app to be in front.
        var front = 6.0
        /// iOS normally answers when its alert is closed. After this long, look for ourselves.
        var answer = 45.0
    }

    private enum Answer {
        case yes, none
        case error(NSError)

        /// "Resource temporarily unavailable", which iOS 26.1 and later sometimes gives until the iPhone is restarted.
        var isBusy: Bool { if case .error(let e) = self { return e.domain == NSPOSIXErrorDomain && e.code == Int(EAGAIN) } else { return false } }
        var code: String {
            switch self {
            case .yes: return "yes"
            case .none: return "nothing"
            case .error(let e): return "\(e.domain) \(e.code)"
            }
        }
    }

    /// A request that ended without iOS reporting the icon.
    private struct Doubt {
        /// What iOS reported instead. Once it reports anything else, it can be believed again.
        let reported: String?
        let isBusy: Bool
        let code: String
    }

    private(set) var status = Status.waiting
    /// The world whose icon iOS reports.
    private(set) var shown = WorldID.dark

    private let settings: AppSettings
    let icons: IconChanging?
    private let available: Set<String>
    private let world: @MainActor () -> WorldID
    private let isInFront: @MainActor () -> Bool
    private let pace: Pace
    private var work: Task<Void, Never>?
    /// Goes up with everything the person chooses.
    private var choice = 0
    private var doubt: Doubt?
    /// The app wasn't in front when it was time to ask.
    private var isPostponed = false
    /// One more try after a refusal is made without being asked for, and no more.
    private var hasTriedAgain = false
    private var history: [String] = []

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

    /// The world whose icon should be showing, or nil while a first world is being chosen.
    ///
    /// Following the iPhone's appearance uses the Light icon, which has a dark version
    /// that iOS shows by itself. Changing icons at sunset would bring up an alert.
    var wanted: WorldID? {
        // While a first world is being chosen, iOS's alert would interrupt every tap.
        guard settings.hasSeenWelcome else { return nil }
        return settings.matchesPhone ? .light : world()
    }

    // MARK: When to check

    /// The world has changed, or the person has asked for another try.
    func follow() {
        choice += 1
        hasTriedAgain = false
        start()
    }

    /// The app has come to the front. iOS's own alert also causes this, so new requests are
    /// only made after a real visit elsewhere. Otherwise one alert could lead to the next.
    func appeared(afterBackground: Bool) {
        look()
        guard work == nil, isPostponed || afterBackground else { return }
        if let doubt, !isPostponed {
            // Without an error that means "later", asking again would only repeat iOS's alert.
            guard doubt.isBusy, !hasTriedAgain else { return }
            hasTriedAgain = true
        }
        start()
    }

    func finish() async { while let work { await work.value } }

    // MARK: Looking

    private func reports(_ id: WorldID) -> Bool {
        guard let icons else { return false }
        // The main icon has no name, and is the same picture as Dark's.
        return icons.alternateIconName == id.iconName || (icons.alternateIconName == nil && id == .dark)
    }

    /// Whether a request is needed. In doubt, what iOS reports can't rule one out.
    private var mustAsk: Bool {
        guard let icons, icons.supportsAlternateIcons, let wanted, available.contains(wanted.iconName) else { return false }
        return doubt != nil || !reports(wanted)
    }

    /// Reads the real situation, without changing anything.
    func look() {
        let reported = icons?.alternateIconName, real = WorldID(iconName: reported)
        if real != shown { shown = real }
        if let doubt, doubt.reported != reported { self.doubt = nil }

        let next: Status
        if icons?.supportsAlternateIcons != true { next = .unsupported }
        else if let wanted {
            if work != nil { next = .waiting }
            else if let doubt { next = .unconfirmed(busy: doubt.isBusy, code: doubt.code) }
            else if reports(wanted) { next = .matching }
            else { next = available.contains(wanted.iconName) ? .waiting : .missing }
        } else { next = .off }
        if next != status { status = next }
    }

    // MARK: Changing

    private func start() {
        // iOS may have caught up since the last request.
        look()
        // A change already under way picks up the new choice when it is done.
        if work == nil, mustAsk {
            work = Task {
                await run()
                work = nil
                look()
            }
        }
        look()
    }

    private func run() async {
        var current: Int
        repeat {
            current = choice
            await pause(pace.settle)
            if current == choice { await change(for: current) }
        } while current != choice
    }

    /// Makes the change for one choice. Returns early when there is a newer one.
    private func change(for current: Int) async {
        guard let icons else { return }
        var tries = 0
        while current == choice, mustAsk, let wanted {
            var waited = 0.0
            while !isInFront(), waited < pace.front { await pause(0.25); waited += 0.25 }
            // The next return to the app picks it up.
            isPostponed = !isInFront()
            guard !isPostponed, current == choice else { return }

            let name = name(for: wanted), knewIt = reports(wanted), first = icons.alternateIconName, began = Date()
            let answer = await ask(icons, for: name)
            let came = await comes(wanted, answer, knewIt, current)
            note("asked for \(name ?? "main icon"), iOS answered \(answer.code), reported \(first ?? "main icon") before and \(icons.alternateIconName ?? "main icon") \(String(format: "%.1f", Date().timeIntervalSince(began))) s later", isFailure: !came)
            if came { doubt = nil; return }

            // Kept even if there is a newer choice by now, because that one may be for the icon iOS wrongly reports.
            doubt = Doubt(reported: icons.alternateIconName, isBusy: answer.isBusy, code: answer.code)
            guard current == choice, answer.isBusy, tries < pace.retries.count else { return }
            await pause(pace.retries[tries])
            tries += 1
            look()
        }
    }

    /// Waits until iOS reports the icon, for a few seconds at most.
    private func comes(_ id: WorldID, _ answer: Answer, _ knewIt: Bool, _ current: Int) async -> Bool {
        // It said so before being asked, so only its answer can tell anything.
        if knewIt { if case .yes = answer { return true } else { return false } }
        for delay in [0] + pace.checks {
            if delay > 0 { await pause(delay) }
            // An error with the right icon is still the right icon. iOS 26.2 has been seen to do that.
            if reports(id) { return true }
            if current != choice { return false }
        }
        return false
    }

    /// iOS may skip a request for the icon it believes to be showing. Dark has a second name, the main icon.
    private func name(for id: WorldID) -> String? {
        doubt != nil && id == .dark && icons?.alternateIconName == id.iconName ? nil : id.iconName
    }

    /// Makes one request. Gives up waiting for the answer eventually, and the caller then checks the icon itself.
    private func ask(_ icons: IconChanging, for name: String?) async -> Answer {
        await withCheckedContinuation { done in
            var isAnswered = false
            @MainActor func answer(_ answer: Answer) {
                guard !isAnswered else { return late() }
                isAnswered = true
                done.resume(returning: answer)
            }
            let limit = Task { @MainActor in await pause(pace.answer); if !isAnswered { answer(.none) } }
            Task { @MainActor in
                do { try await icons.setAlternateIconName(name); answer(.yes) } catch { answer(.error(error as NSError)) }
                limit.cancel()
            }
        }
    }

    /// An answer nobody is waiting for any more. It says nothing about the present choice, but the
    /// icon may have changed behind it, so compare again.
    private func late() {
        look()
        if work == nil, doubt == nil, mustAsk { start() }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    // MARK: For investigating

    private func note(_ text: String, isFailure: Bool) {
        if isFailure { Self.log.error("[icon] \(text, privacy: .public)") } else { Self.log.notice("[icon] \(text, privacy: .public)") }
        history.append("\(Date().formatted(date: .omitted, time: .standard)) \(text)")
        if history.count > 12 { history.removeFirst() }
    }

    /// For the compatibility report. The history shows exactly what iOS said, and when.
    var report: String {
        var text = "Home Screen icon. Wanted: \(wanted?.iconName ?? "left alone"). iOS reports: \(icons?.alternateIconName ?? "main icon"). \(available.count) icons packaged."
        if let doubt { text += " In doubt: iOS answered \(doubt.code)." }
        return ([text] + history).joined(separator: "\n")
    }
}
