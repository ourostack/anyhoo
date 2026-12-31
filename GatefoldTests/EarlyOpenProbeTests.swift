import Foundation
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

@MainActor @Suite(.serialized, .oneHostAtATime) struct EarlyOpenProbeTests {
    private static func ms(_ from: ContinuousClock.Instant) -> Int {
        Int((ContinuousClock.now - from) / .milliseconds(1))
    }

    @Test(.timeLimit(.minutes(15)), .noPageCount) func realOpens() async throws {
        let was = WebWarmup.bookIsOpening
        defer { WebWarmup.bookIsOpening = was }
        for (n, early) in [true, false, true, false, true, false].enumerated() {
            WarmWebView.shared.release()
            WebWarmup.forgetForTest()
            WebWarmup.bookIsOpening = false
            let made = ContinuousClock.now
            await WebWarmup.start()
            if !early {
                let end = ContinuousClock.now + .seconds(30)
                while !WebWarmup.pageIsUp, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
            }
            let up = WebWarmup.pageIsUp
            var taken = 0
            var poll: Task<Int, Never>?
            do {
                let rig = try await LastResortHostTests.rig("early-\(n)") { host in
                    let from = ContinuousClock.now
                    taken = Self.ms(made)
                    poll = Task { @MainActor in
                        while Self.ms(from) < 100_000 {
                            if host.navigator.currentLocation != nil,
                               case .success = await host.navigator.evaluateJavaScript("1") { return Self.ms(from) }
                            try? await Task.sleep(for: .milliseconds(20))
                        }
                        return -1
                    }
                }
                let placed = await poll?.value ?? -2
                print("EARLYPROBE real \(n) early=\(early) up=\(up) hostMadeAt=\(taken)ms firstPage=\(placed)ms")
                rig.model.close()
                rig.window.isHidden = true
            } catch {
                print("EARLYPROBE real \(n) early=\(early) up=\(up) hostMadeAt=\(taken)ms FAILED \(error)")
            }
            try await Task.sleep(for: .seconds(2))
        }
    }

    private final class Server: NSObject, WKURLSchemeHandler {
        var asked: [String: ContinuousClock.Instant] = [:]
        private var stopped = Set<ObjectIdentifier>()

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            asked[url.host() ?? ""] = .now
            let isChapter = url.host() == "chapter"
            Task { @MainActor in
                if isChapter { try? await Task.sleep(for: .milliseconds(15)) }
                guard !self.stopped.contains(ObjectIdentifier(task)) else { return }
                let words = isChapter ? String(repeating: "<p>It is a truth universally acknowledged.</p>", count: 2000) : ""
                let page = Data("<?xml version=\"1.0\" encoding=\"utf-8\"?><!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>x</title></head><body>\(words)</body></html>".utf8)
                task.didReceive(URLResponse(url: url, mimeType: "application/xhtml+xml", expectedContentLength: page.count, textEncodingName: "utf-8"))
                task.didReceive(page)
                task.didFinish()
            }
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }
    }

    private final class Watch: NSObject, WKNavigationDelegate {
        var committed: ContinuousClock.Instant?
        var finished: ContinuousClock.Instant?
        var ended = false
        var failed: String?

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed = .now }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = .now; ended = true }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed = "process"; ended = true }
        private func fail(_ error: any Error) { failed = "\((error as NSError).code)"; ended = true }
    }

    @Test(.timeLimit(.minutes(20))) func rawLoads() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        let root = try #require(window.rootViewController?.view)
        for round in 0 ..< 4 {
            for gap in [0, 340, 1000] {
                for way in ["direct", "stop", "wait", "fresh", "up"] {
                    try await trial(root, round: round, gap: gap, way: way)
                }
            }
        }
    }

    private func made(_ server: Server, in root: UIView) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "early")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 500), configuration: config)
        root.addSubview(web)
        return web
    }

    private func trial(_ root: UIView, round: Int, gap: Int, way: String) async throws {
        let server = Server(), warm = Watch(), own = Watch()
        let start = ContinuousClock.now
        var web = made(server, in: root)
        web.navigationDelegate = warm
        web.load(URLRequest(url: URL(string: "early://warm/index.xhtml")!))
        if way == "up" {
            while !warm.ended, Self.ms(start) < 20_000 { try await Task.sleep(for: .milliseconds(10)) }
        } else {
            try await Task.sleep(for: .milliseconds(gap))
        }
        let wasUp = warm.ended
        let opened = ContinuousClock.now
        if way == "wait" {
            while !warm.ended, Self.ms(opened) < 20_000 { try await Task.sleep(for: .milliseconds(5)) }
        }
        if way == "stop" { web.stopLoading() }
        if way == "fresh" {
            web.removeFromSuperview()
            web = made(server, in: root)
        }
        web.navigationDelegate = own
        let load = web.load(URLRequest(url: URL(string: "early://chapter/one.xhtml")!))
        while own.finished == nil || web.url?.host() != "chapter", Self.ms(opened) < 15_000 {
            try await Task.sleep(for: .milliseconds(5))
        }
        func at(_ time: ContinuousClock.Instant?) -> String {
            time.map { "\(Int(($0 - opened) / .milliseconds(1)))" } ?? "never"
        }
        print("EARLYPROBE raw round=\(round) gap=\(gap) way=\(way) warmUp=\(wasUp) load=\(load != nil) asked=\(at(server.asked["chapter"])) "
            + "committed=\(at(own.committed)) finished=\(at(own.finished)) failed=\(own.failed ?? "-") loading=\(web.isLoading) url=\(web.url?.absoluteString ?? "nil")")
        web.navigationDelegate = nil
        web.removeFromSuperview()
    }
}
