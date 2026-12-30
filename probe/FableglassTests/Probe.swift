import SwiftUI
import UIKit
import Vision
import XCTest
import CameraCore
import WorldKit
@testable import Fableglass

/// Temporary. Presents screens for real and writes down what iOS made of them.
@MainActor
final class Probe: XCTestCase {
    struct Stage<Inner: View>: View {
        let isCover: Bool
        let inner: Inner
        @State private var isShown = false
        var body: some View {
            let ground = WorldBackdrop(moves: false).ignoresSafeArea().onAppear { isShown = true }
            if isCover { ground.fullScreenCover(isPresented: $isShown) { inner } } else { ground.sheet(isPresented: $isShown) { inner } }
        }
    }

    /// The app's sheet, with one suspect changed at a time.
    struct Variant: View {
        let header: Int      // 0 as in the app, 1 only up to the top edge, 2 no background
        let ground: Int      // 0 as in the app, 1 a plain colour, 2 none
        @Environment(\.world) private var world
        var body: some View {
            let sheet = ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(0..<8, id: \.self) { i in WorldSection(title: "Part \(i)") { Text("Everything happens on this iPhone. The app has no account, no analytics, and never sends your photos anywhere.").worldText(.sub).ink() } }
                }.padding(16)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                WorldHeader(title: "About", isCompact: true) { IconButton(symbol: "xmark", label: "Close") {} }.padding(.top, 16)
                    .background {
                        if header == 0 { world.backdrop.color.opacity(0.82).ignoresSafeArea() } else if header == 1 { world.backdrop.color.opacity(0.82).ignoresSafeArea(edges: .top) }
                    }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { EmptyView() }
            .presentationCornerRadius(20)
            if ground == 0 { sheet.presentationBackground { WorldBackdrop(moves: false).overlay(world.backdrop.color.opacity(0.42)).ignoresSafeArea() } }
            else if ground == 1 { sheet.presentationBackground(world.backdrop.color) } else { sheet }
        }
    }

    func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    func dump(_ view: UIView, _ window: UIWindow, _ depth: Int, _ lines: inout [String]) {
        guard lines.count < 170 else { return }
        let f = view.convert(view.bounds, to: window)
        func paint(_ l: CALayer) -> String { l.backgroundColor.map { c in " bg=" + (c.components ?? []).map { String(format: "%.2f", $0) }.joined(separator: ",") } ?? "" }
        lines.append(String(repeating: " ", count: depth) + "\(type(of: view)) [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))] a=\(String(format: "%.2f", view.alpha)) o=\(String(format: "%.2f", view.layer.opacity)) ui=\(view.isUserInteractionEnabled ? 1 : 0) hid=\(view.isHidden ? 1 : 0)\(paint(view.layer))")
        for l in view.layer.sublayers ?? [] where !(l.delegate is UIView) && (l.backgroundColor != nil || l is CAGradientLayer) {
            let r = l.convert(l.bounds, to: window.layer)
            lines.append(String(repeating: " ", count: depth + 1) + "~\(type(of: l)) [\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))] o=\(String(format: "%.2f", l.opacity))\(paint(l))")
        }
        for v in view.subviews { dump(v, window, depth + 1, &lines) }
    }

    func scrolls(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }

    func look(_ name: String, _ view: some View, cover: Bool = false, full: Bool = false) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Stage(isCover: cover, inner: view))
        window.makeKeyAndVisible()
        await pause(2.5)
        print("PROBE ===== \(name), iOS \(UIDevice.current.systemVersion), window \(window.bounds.size), safe \(window.safeAreaInsets)")
        guard let shown = window.rootViewController?.presentedViewController?.view else { print("PROBE nothing was presented"); window.isHidden = true; return }
        if full { var lines: [String] = []; dump(shown, window, 0, &lines); for l in lines { print("PROBE | " + l) } }
        for s in scrolls(shown) {
            let f = s.convert(s.bounds, to: window)
            print("PROBE scroll \(type(of: s)) [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))] content \(Int(s.contentSize.width))x\(Int(s.contentSize.height)) insets \(s.adjustedContentInset) enabled \(s.isScrollEnabled) pan \(s.panGestureRecognizer.isEnabled)")
        }
        let area = shown.convert(shown.bounds, to: window)
        for t in stride(from: 0.05, through: 0.95, by: 0.1) {
            let p = CGPoint(x: area.midX - 60, y: area.minY + area.height * t), hit = window.hitTest(p, with: nil)
            var chain: [String] = [], v = hit
            while let x = v, chain.count < 4 { chain.append("\(type(of: x))"); v = x.superview }
            var isScroll = false; v = hit; while let x = v { if x is UIScrollView { isScroll = true }; v = x.superview }
            print("PROBE hit y=\(Int(p.y)) inScroll=\(isScroll) \(chain.joined(separator: " < ").prefix(230))")
        }
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let cg = try XCTUnwrap(image.cgImage), w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: cg).perform([request])
        for r in (request.results ?? []).sorted(by: { $0.boundingBox.maxY > $1.boundingBox.maxY }) {
            let b = r.boundingBox, x0 = max(0, Int(b.minX * Double(w))), x1 = min(w - 1, Int(b.maxX * Double(w))), y0 = max(0, Int((1 - b.maxY) * Double(h))), y1 = min(h - 1, Int((1 - b.minY) * Double(h)))
            var lo = 255, hi = 0
            if x1 > x0, y1 > y0 { for y in y0...y1 { for x in x0...x1 { let p = Int(px[y * w + x]); lo = min(lo, p); hi = max(hi, p) } } }
            print("PROBE text y=\(y0 / 2) range \(lo)-\(hi) \(r.topCandidates(1).first?.string ?? "")")
        }
        window.isHidden = true
        window.rootViewController = nil
        await pause(0.3)
    }

    func testProbe() async throws {
        let suite = "probe-" + UUID().uuidString, store = UserDefaults(suiteName: suite)!
        store.set(true, forKey: "hasSeenWelcome")
        let settings = AppSettings(store: store), model = try AppModel(settings: settings, icons: nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<4 { try TestCard.photo(width: 1200, height: 800, seed: UInt64(i)).write(to: folder.appendingPathComponent("IMG_000\(i).JPG")) }
        let source = try FolderSource(root: folder)
        var items: [MediaItem] = []
        _ = try source.scan { items += $0 }
        for id in [WorldID.dark, .light] {
            settings.world = id
            func dress(_ v: some View) -> some View { v.environment(model).environment(\.worldID, id).environment(\.savesPower, true) }
            if id == .dark {
                for (h, g) in [(0, 0), (1, 0), (2, 0), (0, 1), (0, 2), (1, 1)] { try await look("variant header \(h) ground \(g)", dress(Variant(header: h, ground: g))) }
            }
            try await look("\(id) about", dress(AboutView()), full: id == .dark)
            try await look("\(id) information", dress(InfoPanel(item: items[0], source: source).presentationDetents([.medium, .large])))
            try await look("\(id) import", dress(ImportSheet(items: items, origin: { _ in .card }) {}))
            try await look("\(id) viewer", dress(MediaViewer(items: items, startAt: items[1].id, source: source, isCard: true, onImport: { _ in }, onConvert: { _ in })), cover: true, full: id == .dark)
        }
    }
}
