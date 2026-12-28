import Foundation
import ObjectiveC
import UIKit
import WebKit

/// Takes a word from the test through a file on this machine (`-TrialCmd <path>`): `kill` ends the web process of the page
/// on screen, as iOS does; `all` ends every web process the app has, so a page being built again is lost too; `count` says
/// how many web views are alive.
@MainActor enum TrialCmd {
    private static let alive = NSHashTable<WKWebView>.weakObjects()
    private static var made = 0
    static func start() {
        guard let path = UserDefaults.standard.string(forKey: "TrialCmd") else { return }
        watch()
        Task { @MainActor in
            while true {
                if let said = try? String(contentsOfFile: path, encoding: .utf8), !said.isEmpty {
                    try? "".write(toFile: path, atomically: false, encoding: .utf8)
                    let answer: String
                    switch said {
                    case "kill": answer = killPages(all: false)
                    case "all": answer = killPages(all: true)
                    case "count": answer = count()
                    case "hidden": answer = killHidden()
                    case let word where word.hasPrefix("stall "): answer = stall(Double(word.dropFirst(6)) ?? 30)
                    default: answer = "unknown"
                    }
                    readerLog.notice("TRIAL: \(said, privacy: .public): \(answer, privacy: .public)")
                    try? answer.write(toFile: path + ".out", atomically: true, encoding: .utf8)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    private static func watch() {
        let sel = NSSelectorFromString("initWithFrame:configuration:")
        guard let method = class_getInstanceMethod(WKWebView.self, sel) else { return }
        typealias Init = @convention(c) (Unmanaged<AnyObject>, Selector, CGRect, AnyObject) -> Unmanaged<AnyObject>?
        let old = unsafeBitCast(method_getImplementation(method), to: Init.self)
        let new: @convention(block) (Unmanaged<AnyObject>, CGRect, AnyObject) -> Unmanaged<AnyObject>? = { me, frame, configuration in
            let out = old(me, sel, frame, configuration)
            if let out, let web = out.takeUnretainedValue() as? WKWebView { MainActor.assumeIsolated { alive.add(web); made += 1 } }
            return out
        }
        method_setImplementation(method, imp_implementationWithBlock(new))
    }
    private static func pid(_ web: WKWebView) -> Int32? {
        guard let p = (web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, p > 0 else { return nil }
        return p
    }
    private static func count() -> String {
        let all = alive.allObjects
        return "alive \(all.count) in a window \(all.filter { $0.window != nil }.count) processes \(Set(all.compactMap(pid)).count) made \(made)"
    }
    /// Ends the web processes of every page not on screen, as iOS does when it is short of memory.
    private static func killHidden() -> String {
        let seen = Set(alive.allObjects.filter(onScreen).compactMap(pid))
        let pids = Set(alive.allObjects.compactMap(pid)).subtracting(seen)
        return "ended \(pids.filter { kill($0, SIGKILL) == 0 }.count) of \(pids.count) hidden"
    }
    /// Freezes every web process the app has, and each new one, for this long: a page that never says it loaded.
    private static func stall(_ seconds: Double) -> String {
        Task { @MainActor in
            let end = Date().addingTimeInterval(seconds)
            var held: Set<Int32> = []
            while Date() < end {
                for p in Set(alive.allObjects.compactMap(pid)) where !held.contains(p) { if Darwin.kill(p, SIGSTOP) == 0 { held.insert(p) } }
                try? await Task.sleep(for: .milliseconds(30))
            }
            for p in held { _ = Darwin.kill(p, SIGCONT) }
            readerLog.notice("TRIAL: froze \(held.count, privacy: .public) web processes for \(seconds, privacy: .public) s")
        }
        return "freezing for \(Int(seconds)) s"
    }
    private static func onScreen(_ web: WKWebView) -> Bool {
        guard let window = web.window, !window.isHidden, web.convert(web.bounds, to: window).insetBy(dx: 20, dy: 20).intersects(window.bounds) else { return false }
        var v: UIView? = web
        while let u = v { if u.isHidden || u.alpha <= 0.01 { return false }; v = u.superview }
        return true
    }
    private static func killPages(all: Bool) -> String {
        var pids: Set<Int32> = []
        for web in alive.allObjects {
            if all { if let p = pid(web) { pids.insert(p) }; continue }
            guard let window = web.window, !window.isHidden, let p = pid(web),
                  web.convert(web.bounds, to: window).insetBy(dx: 20, dy: 20).intersects(window.bounds) else { continue }
            var v: UIView? = web, seen = true
            while let u = v { if u.isHidden || u.alpha <= 0.01 { seen = false }; v = u.superview }
            if seen { pids.insert(p) }
        }
        return "ended \(pids.filter { kill($0, SIGKILL) == 0 }.count) of \(pids.count)"
    }
}
