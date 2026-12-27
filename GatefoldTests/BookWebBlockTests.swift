import Network
import os
import ReadiumNavigator
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// A book's pages ask the web for nothing (gatefold#1192): a server named by an image in a chapter would learn when the
/// book is open. Each server here is a listener on this device that counts who connects and hangs up. The addresses are
/// `https`, so App Transport Security lets the page try them; the connection is the leak, whatever would follow it.
@MainActor @Suite(.serialized, .oneHostAtATime) struct BookWebBlockTests {
    final class Server: Sendable {
        let port: UInt16
        private let listener: NWListener
        private let asked: OSAllocatedUnfairLock<Int>
        var connections: Int { asked.withLock { $0 } }

        init() async throws {
            let listener = try NWListener(using: .tcp, on: .any)
            let counter = OSAllocatedUnfairLock(initialState: 0)
            listener.newConnectionHandler = { connection in
                counter.withLock { $0 += 1 }
                connection.cancel()
            }
            let started = OSAllocatedUnfairLock(initialState: false)
            let up: Bool = await withCheckedContinuation { done in
                listener.stateUpdateHandler = { state in
                    let answer: Bool
                    switch state {
                    case .ready: answer = true
                    case .waiting, .failed, .cancelled: answer = false
                    default: return
                    }
                    let first = started.withLock { was in defer { was = true }; return !was }
                    if first { done.resume(returning: answer) }
                }
                listener.start(queue: .global())
            }
            let port = listener.port?.rawValue
            self.listener = listener
            asked = counter
            self.port = port ?? 0
            try #require(up && port != nil, "the test's server didn't start")
        }

        func stop() { listener.cancel() }
    }

    private static let kinds = ["stylesheet", "preconnect", "image", "video", "font", "frame", "socket", "fetch", "script"]

    private static func servers() async throws -> [String: Server] {
        var servers: [String: Server] = [:]
        for kind in kinds { servers[kind] = try await Server() }
        return servers
    }

    /// A page that asks a server of its own for each kind of thing a chapter can name.
    private static func page(_ servers: [String: Server]) -> String {
        func at(_ kind: String, _ scheme: String = "https") -> String { "\(scheme)://127.0.0.1:\(servers[kind]?.port ?? 0)/a" }
        return """
        <!DOCTYPE html><html><head><link rel="preconnect" href="\(at("preconnect"))">
        <style>@font-face { font-family: Web; src: url("\(at("font"))"); }</style></head><body><p>Words.</p>
        <img src="\(at("image"))"><iframe src="\(at("frame"))"></iframe>
        <video src="\(at("video"))" preload="auto" muted></video>
        <script>
        document.fonts.load('16px Web').catch(() => {});
        fetch('\(at("fetch"))', { mode: 'no-cors' }).catch(() => {});
        try { new WebSocket('\(at("socket", "wss"))'); } catch (e) {}
        const css = document.createElement('link'); css.rel = 'stylesheet'; css.href = '\(at("stylesheet"))';
        document.head.append(css);
        const js = document.createElement('script'); js.src = '\(at("script"))';
        js.onerror = () => { window.lastFailed = true; };
        document.body.append(js);
        </script></body></html>
        """
    }

    /// On the screen, as a book's page is: a web view in no window counts as hidden, and WebKit holds a hidden page's video.
    private static func shown(_ web: WKWebView) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        web.frame = host.view.bounds
        host.view.addSubview(web)
        return window
    }

    private static func silent(_ servers: [String: Server]) -> [String] { kinds.filter { servers[$0]?.connections == 0 } }

    /// Plays the page's video once the page has one, as he would: an iPhone's web view fetches none of a video until it
    /// is played, whatever its `preload` says, and a script run from the app counts as his tap (run 51837084899, where
    /// the page without the rules never asked for its video in 30 s).
    private static func playVideo(in web: WKWebView) async throws {
        let play = """
        (() => { const v = document.querySelector('video'); if (!v) return false;
        v.load(); v.play().catch(() => {}); return true; })()
        """
        for _ in 0..<600 {
            if (try? await web.evaluateJavaScript(play) as? Bool) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the page never had its video")
    }

    @Test(.timeLimit(.minutes(3))) func aPageWithTheRulesAsksNoServer() async throws {
        // Without the rules each server hears from the page, so a silent one below is the rules' doing.
        let open = try await Self.servers()
        defer { open.values.forEach { $0.stop() } }
        // Both pages stay up for the whole test: a web view let go stops asking.
        let plain = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let plainWindow = try Self.shown(plain)
        defer { plainWindow.isHidden = true }
        let began = ContinuousClock.now
        plain.loadHTMLString(Self.page(open), baseURL: nil)
        try await Self.playVideo(in: plain)
        for _ in 0..<600 where !Self.silent(open).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let took = ContinuousClock.now - began
        let unasked = Self.silent(open)
        try #require(unasked.isEmpty, "without the rules the page never asked for its \(unasked.joined(separator: ", ")), so their silence would prove nothing")

        await BookWebBlock.ready()
        let blocked = try await Self.servers()
        defer { blocked.values.forEach { $0.stop() } }
        let config = WKWebViewConfiguration()
        BookWebBlock.guardPage(config.userContentController)
        let guarded = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: config)
        let guardedWindow = try Self.shown(guarded)
        defer { guardedWindow.isHidden = true }
        guarded.loadHTMLString(Self.page(blocked), baseURL: nil)
        try await Self.playVideo(in: guarded)
        // The page's last request has failed, then as long again as the open page took to ask for everything.
        var failed = false
        for _ in 0..<600 where !failed {
            try await Task.sleep(for: .milliseconds(50))
            failed = (try? await guarded.evaluateJavaScript("window.lastFailed === true") as? Bool) == true
        }
        #expect(failed, "the page's last request never failed")
        try await Task.sleep(for: max(took, .seconds(1)))
        let asked = Self.kinds.filter { (blocked[$0]?.connections ?? 0) > 0 }
        #expect(asked.isEmpty, "the page asked a server for its \(asked.joined(separator: ", "))")
    }

    /// The page he reads in has the rules: an image added to it never reaches its server.
    @Test(.timeLimit(.minutes(5)), .noPageCount) func theReadersOwnPageAsksNoServer() async throws {
        await BookWebBlock.ready()
        let server = try await Server()
        defer { server.stop() }
        let rig = try await LastResortHostTests.rig("web-block")
        defer { rig.model.close(); rig.window.isHidden = true }
        let add = """
        (() => { const i = document.createElement('img'); i.onerror = () => { window.imageFailed = true; };
        i.src = 'https://127.0.0.1:\(server.port)/a.png'; document.body.append(i); return true; })()
        """
        var added = false
        for _ in 0..<600 where !added {
            if case let .success(value) = await rig.host.navigator.evaluateJavaScript(add) { added = value as? Bool == true }
            if !added { try await Task.sleep(for: .milliseconds(50)) }
        }
        try #require(added, "the reader's page never took the image")
        var failed = false
        for _ in 0..<600 where !failed {
            try await Task.sleep(for: .milliseconds(50))
            if case let .success(value) = await rig.host.navigator.evaluateJavaScript("window.imageFailed === true") { failed = value as? Bool == true }
        }
        #expect(failed, "the image never failed")
        #expect(server.connections == 0, "the reader's page asked the image's server")
    }
}
