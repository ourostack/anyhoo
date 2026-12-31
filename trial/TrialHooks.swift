import Foundation
import GatefoldCore
import ObjectiveC
import ReadiumShared
import UIKit
import WebKit

/// Takes a word from the test through a file on this machine (`-TrialCmd <path>`): `kill` ends the web process of the page
/// on screen, as iOS does; `all` ends every web process the app has, so a page being built again is lost too; `count` says
/// how many web views are alive. `do <move>` makes one of the reader's own moves now; `arm size|settled <ms> <move>` makes it
/// that long after the window next changes size, or after the next layout settles, and notes when it did in `<path>.armed`.
/// `arm late <ms> <move>` is `arm size`, and then has the reader told once more of the page he left, as a layout's late report
/// does: after the layout has settled and the jump's own call is back, before the page it went to is reported.
/// `tops` and `where` measure a page of the Own English book. `stale` makes the page report its file's start. `<path>.touch` holds each touch's time since the last layout settled.
@MainActor enum TrialCmd {
    private static let alive = NSHashTable<WKWebView>.weakObjects()
    private static var made = 0
    static weak var model: ReaderModel?
    /// A jump to a place loses its chapter's load too (`patch.py`), from the first `do place` on.
    static var losesPlaceLoads = false
    /// His jumps by the scrubber, by number since the book opened, that Readium refuses until their limit (`patch.py`).
    static var refused: Set<Int> = []
    /// `refuse 1,2`: the next one and the one after.
    private static func refuse(_ which: String) -> String {
        guard let model else { return "no reader" }
        let from = model.hisJumpsMadeForTest
        refused = Set(which.split(separator: ",").compactMap { Int($0) }.map { $0 + from })
        return "refusing \(refused.sorted())"
    }
    /// The place the reader names now.
    private static func where_() -> String {
        guard let at = model?.location else { return "none" }
        return "\(at.href.string.split(separator: "/").last.map(String.init) ?? "?") \(at.locations.progression ?? -1)"
    }
    /// Shows the slip at the foot (`landed`) or the top, again every 2 s for 20 s, so it can be measured.
    private static func slip(_ landed: Bool) -> String {
        guard let model else { return "no reader" }
        Task { @MainActor in
            for _ in 0..<10 {
                model.showSlip(.ownPlace(pagesAway: 12, passage: "the lamp on the long table burned low while the rain went on"), kind: landed ? .landed : .ahead)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        return "slip"
    }
    /// The first heading line that holds these words: whether all of it is on the screen, its edges, and where the clear part begins.
    private static func heading(_ words: String) async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        let script = "(()=>{for(const e of document.querySelectorAll('h1,h2,h3')){const w=document.createTreeWalker(e,NodeFilter.SHOW_TEXT);let t;while(t=w.nextNode()){if(!t.data.includes('\(words)'))continue;const r=document.createRange();r.selectNodeContents(t);const q=[...r.getClientRects()].filter(b=>b.width>1)[0];if(q)return [q.left,q.top,q.right,q.bottom,window.innerWidth].join(',')}}return ''})()"
        let q = await js(web, script).split(separator: ",").compactMap { Double($0) }
        guard q.count == 5 else { return "none" }
        let b = bars(web), lower = max(0, -web.scrollView.contentOffset.y), top = b.y + q[1] + lower, bottom = b.y + q[3] + lower
        let across = q[0] > -2 && q[2] < q[4] + 2, down = bottom > b.y && top < b.y + web.bounds.height
        let said = !across || !down ? "OFF" : top < b.top - 2 || bottom > b.bottom + 2 ? "COVERED" : "ON"
        return "\(said) \(Int(top)) \(Int(b.top)) \(Int(q[0])) \(Int(q[4]))"
    }
    private static var rise: TrialRise?
    /// Main is held this long between a reopen asking for its reader and UIKit getting it (`patch.py`), as a busy launch does.
    static var reopenStall: Double? {
        let s = UserDefaults.standard.double(forKey: "TrialReopenStall")
        return s > 0 ? s : nil
    }
    static func hold(_ seconds: Double) async {
        block(seconds)
        try? await Task.sleep(for: .milliseconds(500))
    }
    private static func block(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    private static var file = ""
    private static var settledAt = Date.distantPast, sizedAt = Date.distantPast
    private static var settles = 0, sizes = 0, lifts = 0
    private static var lastReflow = "", lastSize = CGSize.zero
    static func start() {
        guard let path = UserDefaults.standard.string(forKey: "TrialCmd") else { return }
        file = path
        watch(); watchTouches(); watchLayout(); rise = TrialRise(file + ".moved")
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
                    case let word where word.hasPrefix("do "): answer = act(String(word.dropFirst(3)))
                    case let word where word.hasPrefix("arm "): answer = arm(word)
                    case "tops": answer = await tops()
                    case "range": answer = await range()
                    case let word where word.hasPrefix("side "): answer = await side(String(word.dropFirst(5)))
                    case let word where word.hasPrefix("seq "): answer = sequence(String(word.dropFirst(4)))
                    case "seen": answer = await seen()
                    case "words": answer = await wordsShown()
                    case "loc": answer = where_()
                    case let word where word.hasPrefix("refuse "): answer = refuse(String(word.dropFirst(7)))
                    case let word where word.hasPrefix("text "): answer = await heading(String(word.dropFirst(5)))
                    case let word where word.hasPrefix("slip "): answer = slip(word.hasSuffix("landed"))
                    case "stale": answer = await stale()
                    case let word where word.hasPrefix("where "): answer = await place(String(word.dropFirst(6)))
                    default: answer = "unknown"
                    }
                    readerLog.notice("TRIAL: \(said, privacy: .public): \(answer, privacy: .public)")
                    try? answer.write(toFile: path + ".out", atomically: true, encoding: .utf8)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    // MARK: When the layout changes

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }
    private static func watchLayout() {
        Task { @MainActor in
            while true {
                if let size = window?.bounds.size, size != lastSize { if lastSize != .zero { sizes += 1; sizedAt = Date() }; lastSize = size }
                if let now = model?.reflowProbe, now != lastReflow { lastReflow = now; if now.hasSuffix("settled") { settles += 1; settledAt = Date() } }
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
    }
    private static func ms(_ since: Date) -> Int { since == .distantPast ? -1 : Int(Date().timeIntervalSince(since) * 1000) }
    private static func watchTouches() {
        let sel = #selector(UIWindow.sendEvent(_:))
        guard let method = class_getInstanceMethod(UIWindow.self, sel) else { return }
        typealias Send = @convention(c) (UIWindow, Selector, UIEvent) -> Void
        let old = unsafeBitCast(method_getImplementation(method), to: Send.self)
        let new: @convention(block) (UIWindow, UIEvent) -> Void = { me, event in
            MainActor.assumeIsolated {
                if event.allTouches?.contains(where: { $0.phase == .ended }) == true { lifts += 1 }
                if event.allTouches?.contains(where: { $0.phase == .began }) == true {
                    try? "\(ms(settledAt)) \(lastReflow)".write(toFile: file + ".touch", atomically: true, encoding: .utf8)
                }
            }
            old(me, sel, event)
        }
        method_setImplementation(method, imp_implementationWithBlock(new))
    }
    private static func arm(_ word: String) -> String {
        let parts = word.split(separator: " ", maxSplits: 3).map(String.init)
        guard parts.count == 4, let delay = Int(parts[2]) else { return "bad arm" }
        if parts[1] == "touch" || parts[1] == "land" { return armOther(parts[1], delay, parts[3]) }
        let late = parts[1] == "late", bySize = parts[1] == "size" || late, from = bySize ? sizes : settles
        Task { @MainActor in
            let end = Date().addingTimeInterval(60)
            while (bySize ? sizes : settles) == from, Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
            guard (bySize ? sizes : settles) != from else { try? "never".write(toFile: file + ".armed", atomically: true, encoding: .utf8); return }
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            let when = "\(ms(sizedAt)) ms after the size, \(ms(settledAt)) ms after a layout settled, reflow \(lastReflow)"
            let left = model?.location, settlesBefore = settles, reflowBefore = lastReflow
            moveBack = false
            var did = act(parts[3])
            if late { did += "; " + (await lateReport(of: left, settlesBefore, reflowBefore)) }
            readerLog.notice("TRIAL: \(parts[3], privacy: .public) \(when, privacy: .public): \(did, privacy: .public)")
            try? "\(did); \(when)".write(toFile: file + ".armed", atomically: true, encoding: .utf8)
        }
        return "armed"
    }

    /// `touch <ms> <move>`: that long after his finger next lifts. `land <ms>`: turns the window that long after the page he
    /// asked for is first reported, sooner than a test's own hand can.
    private static func armOther(_ kind: String, _ delay: Int, _ move: String) -> String {
        let from = lifts, place = model?.location
        Task { @MainActor in
            let end = Date().addingTimeInterval(60)
            @MainActor func came() -> Bool {
                if kind == "touch" { return lifts != from }
                guard let now = model?.location else { return false }
                return now.href.string != place?.href.string
            }
            while !came(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
            guard came() else { try? "never".write(toFile: file + ".armed", atomically: true, encoding: .utf8); return }
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            let did = kind == "touch" ? act(move) : turnWindow()
            readerLog.notice("TRIAL: \(kind, privacy: .public) \(delay, privacy: .public) ms: \(did, privacy: .public)")
            try? "\(did), \(delay) ms after".write(toFile: file + ".armed", atomically: true, encoding: .utf8)
        }
        return "armed"
    }
    private static func turnWindow() -> String {
        guard let scene = window?.windowScene, let size = window?.bounds.size else { return "no window" }
        let wide = size.width > size.height
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: wide ? .portrait : .landscapeRight)) { error in
            readerLog.notice("TRIAL: the window wouldn't turn: \(error.localizedDescription, privacy: .public)")
        }
        return "asked the window to turn"
    }
    /// `<move> ~ <ms> ~ <move>`: moves made by the app itself, that long apart, none waiting for the one before.
    private static func sequence(_ word: String) -> String {
        let steps = word.components(separatedBy: " ~ "), from = model?.location?.href.string
        Task { @MainActor in
            for step in steps {
                if let wait = Int(step) { try? await Task.sleep(for: .milliseconds(wait)); continue }
                if step == "landed" {
                    let end = Date().addingTimeInterval(60)
                    while model?.location?.href.string == from, Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
                    continue
                }
                let did = step == "window" ? turnWindow() : act(step)
                readerLog.notice("TRIAL: \(step, privacy: .public): \(did, privacy: .public)")
            }
            try? "done".write(toFile: file + ".armed", atomically: true, encoding: .utf8)
        }
        return "started"
    }
    /// The part of its chapter the page on screen shows, as two shares.
    private static func range() async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        return await js(web, "(()=>{const e=document.scrollingElement;if(e.scrollWidth>innerWidth*1.5){const x=Math.abs(e.scrollLeft);return x/e.scrollWidth+' '+(x+innerWidth)/e.scrollWidth}return e.scrollTop/e.scrollHeight+' '+(e.scrollTop+innerHeight)/e.scrollHeight})()")
    }
    /// `<chapter> <paragraph>`: where that paragraph's first word is on the screen, across and down, as shares of it.
    private static func side(_ what: String) async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        let parts = what.split(separator: " ").compactMap { Int($0) }
        guard parts.count == 2 else { return "bad side" }
        let n = parts[0] * 100000 + parts[1] * 100
        return await js(web, "(()=>{const w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);let t;while(t=w.nextNode()){const i=t.data.indexOf('\(n)');if(i<0)continue;const r=document.createRange();r.setStart(t,i);r.setEnd(t,i+6);const b=r.getClientRects()[0];return b?b.left/innerWidth+' '+b.top/innerHeight:'none'}return 'none'})()")
    }

    /// The jump's own call has come back.
    private static var moveBack = false
    private static func lateReport(of left: Locator?, _ settlesBefore: Int, _ reflowBefore: String) async -> String {
        guard let left, let model else { return "no page to report" }
        let end = Date().addingTimeInterval(30)
        func placed() -> Bool { settles > settlesBefore || (lastReflow != reflowBefore && (lastReflow.hasSuffix("placed") || lastReflow.hasSuffix("settled"))) || (reflowBefore.hasSuffix("placed") || reflowBefore.hasSuffix("settled")) && sizedAt < settledAt }
        while Date() < end {
            if let now = model.location, now.href.string != left.href.string { return "NO GAP for a late report (call back \(moveBack), layout placed \(placed()))" }
            if moveBack, placed() {
                await model.locationDidChange(left)
                return "LATE REPORT given, \(ms(settledAt)) ms after a layout settled, reflow \(lastReflow)"
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return "NO GAP for a late report in 30 s (call back \(moveBack), reflow \(lastReflow))"
    }

    // MARK: The reader's own moves, by the calls its buttons, links and gestures make

    private static let words = "the lamp on the long table burned low while the rain went on over the roofs and nobody spoke of the letter".split(separator: " ").map(String.init)
    private static func act(_ word: String) -> String {
        guard let model else { return "no reader" }
        let parts = word.split(separator: " ").map(String.init)
        func link(_ href: String) -> ReadiumShared.Link? {
            let name = href.split(separator: "#").map(String.init)
            guard let at = model.publication.readingOrder.first(where: { $0.href.hasSuffix(name[0]) }) else { return nil }
            return ReadiumShared.Link(href: at.href + (name.count > 1 ? "#" + name[1] : ""), mediaType: at.mediaType)
        }
        switch parts.first {
        case "turn": return model.host.map { "turn \($0.turn(forward: true))" } ?? "no host"
        case "turnback": return model.host.map { "turn back \($0.turn(forward: false))" } ?? "no host"
        case "back": Task { await model.goBack(); moveBack = true }; return "back"
        case "jump":
            guard let to = parts.last.flatMap(Double.init) else { return "bad jump" }
            Task { await model.go(toProgression: to, rememberBack: true); moveBack = true }
            return "jump"
        case "two":
            Task { await model.go(toProgression: 0.45, rememberBack: true) }
            Task { try? await Task.sleep(for: .milliseconds(150)); await model.go(toProgression: 0.85, rememberBack: true) }
            return "two jumps"
        case "link":
            guard let to = link(parts.last ?? "") else { return "no such link" }
            Task { await model.follow(to); moveBack = true }
            return "link"
        case "contents":
            let name = parts.dropFirst().joined(separator: " ")
            guard let entry = model.toc.first(where: { $0.title.contains(name) }) else { return "no such entry" }
            Task { await model.go(to: entry); moveBack = true }
            return "contents"
        case "place":
            guard parts.count >= 3, let c = Int(parts[1]), let p = Int(parts[2]), let at = link("c\(c).xhtml") else { return "bad place" }
            let ks = parts.count > 3 ? 35..<45 : 0..<10
            let text = ks.map { words[(p + $0) % 20] + String(c * 100000 + p * 100 + $0) }.joined(separator: " ")
            let to = Locator(href: at.url(), mediaType: at.mediaType ?? .xhtml, locations: .init(progression: parts.count > 3 ? 0.999 : Double(p - 1) / 60), text: .init(highlight: text))
            losesPlaceLoads = true
            Task { await model.go(to: to, rememberBack: true); moveBack = true }
            return "place"
        default: return "unknown move"
        }
    }

    // MARK: Where words are

    private static func js(_ web: WKWebView, _ script: String) async -> String {
        await withCheckedContinuation { done in web.evaluateJavaScript(script) { out, _ in done.resume(returning: out as? String ?? "") } }
    }
    private static func bars(_ web: WKWebView) -> (y: CGFloat, top: CGFloat, bottom: CGFloat) {
        let y = web.convert(web.bounds, to: nil).minY, safe = web.window?.safeAreaInsets ?? .zero, inset = web.scrollView.adjustedContentInset
        return (y, max(y + inset.top, safe.top), min(y + web.bounds.height - inset.bottom, (web.window?.bounds.height ?? 0) - safe.bottom))
    }
    /// The numbers of the first and last words drawn on the screen, read from the page itself: the app's own marker for
    /// UI tests stays on the page before when Readium isn't told of a move.
    private static func seen() async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        let h = Int(web.bounds.height)
        return await js(web, "(()=>{const h=\(h),out=[];for(const p of document.querySelectorAll('p')){const b=p.getBoundingClientRect();if(b.bottom<=0||b.top>=h)continue;const w=document.createTreeWalker(p,NodeFilter.SHOW_TEXT);let t;while(t=w.nextNode()){for(const m of t.data.matchAll(/\\d{6,7}/g)){const r=document.createRange();r.setStart(t,m.index);r.setEnd(t,m.index+m[0].length);const q=r.getClientRects()[0];if(q&&q.top>=0&&q.bottom<=h&&q.left>=-1&&q.right<=innerWidth+1)out.push(m[0])}}}return out.length?out[0]+' '+out[out.length-1]:'none'})()")
    }
    /// The page tells Readium, by its script's own message, that it stands at its file's start, as a file just loaded again
    /// does (#152). Nothing on the screen moves.
    private static func stale() async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        return await js(web, "(()=>{window.webkit.messageHandlers.progressionChanged.postMessage({first:0,last:0.05});return 'told the start, page at '+Math.round(window.scrollY)})()")
    }
    /// The words drawn on the screen, read from the page itself, for a book without numbers.
    private static func wordsShown() async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        let h = Int(web.bounds.height)
        return await js(web, "(()=>{const h=\(h),out=[],w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);let t;while(t=w.nextNode()){if(!t.data.trim())continue;const a=document.createRange();a.selectNodeContents(t);if(![...a.getClientRects()].some(q=>q.bottom>0&&q.top<h&&q.right>0&&q.left<innerWidth))continue;for(const m of t.data.matchAll(/\\S+/g)){const r=document.createRange();r.setStart(t,m.index);r.setEnd(t,m.index+m[0].length);const q=r.getClientRects()[0];if(q&&q.bottom>0&&q.top<h&&q.right>0&&q.left<innerWidth)out.push(m[0])}}return out.join(' ')||'none'})()")
    }
    private static func tops() async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        let read = await js(web, "[...document.querySelectorAll('p')].map(p=>{const n=(p.textContent.match(/\\d{6,7}/)||[0])[0];return n?(Math.floor(n/100)%1000)+':'+Math.round(p.getBoundingClientRect().top+window.scrollY):''}).filter(s=>s).join(' ')")
        return "\(Int(web.bounds.height)) \(Int(web.scrollView.adjustedContentInset.top)) \(read)"
    }
    /// `<chapter> <paragraph> [end]`, `#id` or `h1`: that line's place on the screen, and whether a bar covers it.
    private static func place(_ what: String) async -> String {
        guard let web = alive.allObjects.first(where: onScreen) else { return "none" }
        let parts = what.split(separator: " ").map(String.init), end = parts.count > 2
        let script: String
        if parts.count == 1 {
            script = "(()=>{const e=document.querySelector('\(parts[0])');if(!e)return '';const r=e.getClientRects()[0];return r?r.top+','+r.bottom:''})()"
        } else {
            let n = (Int(parts[0]) ?? 0) * 100000 + (Int(parts[1]) ?? 0) * 100 + (end ? 44 : 0)
            script = "(()=>{const w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);let t;while(t=w.nextNode()){const m=t.data.match(/\\d{6,7}/g);if(!m||!m.includes('\(n)'))continue;const i=t.data.indexOf('\(n)'),r=document.createRange();r.setStart(t,i);r.setEnd(t,i+6);const b=r.getClientRects()[0];return b?b.top+','+b.bottom:''}return ''})()"
        }
        let at = await js(web, script).split(separator: ",").compactMap { Double($0) }
        guard at.count == 2 else { return "none" }
        // Above its top the page says it is scrolled 0, though the scroll view shows it lower by its top inset.
        let b = bars(web), lower = max(0, -web.scrollView.contentOffset.y), top = b.y + at[0] + lower, bottom = b.y + at[1] + lower
        let verdict = bottom < b.y || top > b.y + web.bounds.height ? "OFF THE SCREEN" : top < b.top - 2 ? "COVERED at the top" : bottom > b.bottom + 2 ? "COVERED at the bottom" : "CLEAR"
        return "\(verdict): line \(Int(top)) to \(Int(bottom)), clear part \(Int(b.top)) to \(Int(b.bottom)), page at \(Int(web.scrollView.contentOffset.y))"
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
        // A chapter still on its way is hidden by its scroll view alone.
        guard web.scrollView.alpha > 0.01, let window = web.window, !window.isHidden, web.convert(web.bounds, to: window).insetBy(dx: 20, dy: 20).intersects(window.bounds) else { return false }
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

/// How far from its place the reader is drawn as it comes up: every frame from launch, by what is on the screen
/// (the presentation layer), not by where it is going.
@MainActor final class TrialRise: NSObject {
    private let path: String
    private var link: CADisplayLink?
    private var most = 0.0, frames = 0, moving = 0
    init(_ path: String) {
        self.path = path
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    @objc private func frame() {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window, let view = window.rootViewController?.presentedViewController?.viewIfLoaded, view.window != nil,
              let drawn = view.layer.presentation(), let place = window.layer.presentation() else { return }
        let off = abs(Double(drawn.convert(drawn.bounds, to: place).minY))
        frames += 1
        if off > 1 { moving += 1 }
        most = max(most, off)
        if frames % 20 == 0 { try? "\(Int(most)) points at most, \(moving) of \(frames) frames away from its place".write(toFile: path, atomically: true, encoding: .utf8) }
        if frames >= 300 { link?.invalidate(); link = nil }
    }
}
