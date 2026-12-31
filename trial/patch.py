"""Adds the same test-only hooks to either build's commit. Every anchor must be there exactly once."""
import re, subprocess, sys, os
here = os.path.dirname(os.path.abspath(__file__))
def sub(path, pattern, new):
    s = open(path).read()
    s2, n = re.subn(pattern, lambda m: new.replace("@@", m.group(0)), s, flags=re.M)
    assert n == 1, f"{path}: {pattern!r} matched {n} times"
    open(path, "w").write(s2)
# Diagnostic reports go to a file on this machine and nowhere else.
T = "Gatefold/Sync/GatefoldTelemetry.swift"
sub(T, r"^    static func loadConfiguration\(bundle: Bundle = \.main\) -> Configuration\? \{$",
    '''@@
        if UserDefaults.standard.string(forKey: "TrialSink") != nil { return Configuration(apiKey: "trial", captureURL: URL(string: "http://127.0.0.1:9/")!) }''')
sub(T, r"^    static let sendWithBackgroundTime: @Sendable \(URLRequest\) -> Void = \{ request in$",
    '''@@
        if let sink = UserDefaults.standard.string(forKey: "TrialSink") {
            if !FileManager.default.fileExists(atPath: sink) { _ = FileManager.default.createFile(atPath: sink, contents: nil) }
            if let h = FileHandle(forWritingAtPath: sink) { _ = try? h.seekToEnd(); try? h.write(contentsOf: (request.httpBody ?? Data()) + Data("\\n".utf8)); try? h.close() }
            return
        }''')
sub("Gatefold/App/AppModel.swift", r"^        startCalled = true$", "@@\n        TrialCmd.start()")
M = "Gatefold/Reader/ReaderModel.swift"
sub(M, r"^        if LaunchOptions\.probeJumps != nil, !jumpProbeRan \{.*$", "        if !isWarming { TrialCmd.model = self }\n@@")
# A chapter whose reload loses its load too, so the app has to place it itself (the last resort).
sub("Gatefold/Reader/ReaderHostController.swift", r"^    var chapterLoadsToLose = 1$", '    var chapterLoadsToLose = max(1, UserDefaults.standard.integer(forKey: "TrialLoadsToLose"))')
# A jump to a place (a bookmark, a highlight, the scrubber) can lose its chapter's load too, once the trial asks for one:
# the app's own test hook loses only a link's or a Contents row's. The book's opening is never touched.
sub("Gatefold/Reader/ReaderHostController.swift", r"^        if losesLoadForTest, loseNextChapterLoad \|\| \(LaunchOptions\.isUITest && LaunchOptions\.loseChapterLoad\), !chapterLoadLost \{$",
    "        if losesLoadForTest || TrialCmd.losesPlaceLoads, loseNextChapterLoad || (LaunchOptions.isUITest && LaunchOptions.loseChapterLoad), !chapterLoadLost {")
# A whole iPad page of the made-up book's long words is read, not its first 2400 letters.
sub(M, r"String\(text\.prefix\(2400\)\)", "String(text.prefix(12000))")
# A reopen's reader can be held back as a busy launch does, the same way in both builds: asked for, main held, then given to UIKit.
G = "Gatefold/App/GatefoldApp.swift"
sub(G, r"^    @State private var reader: ReaderModel\?$", "@@\n    @State private var trialHeld = false")
g = open(G).read()
olds = [".fullScreenCover(item: $reader) { model in", ".fullScreenCover(item: readerHeldBack ? .constant(nil) : $reader) { model in"]
assert sum(g.count(o) for o in olds) == 1, "the reader's cover"
for o in olds: g = g.replace(o, ".fullScreenCover(item: trialHeld ? .constant(nil) : $reader) { model in")
open(G, "w").write(g)
sub(G, r"^                    withTransaction\(still\) \{ reader = model \}$", """                    trialHeld = TrialCmd.reopenStall != nil
@@
                    if let stall = TrialCmd.reopenStall { Task { await TrialCmd.hold(stall); trialHeld = false } }""")
# Any of his jumps can find Readium busy until its limit, not only one: numbered from the asking.
sub("Gatefold/Reader/ReaderHostController.swift", r"^        if let busy = LaunchOptions\.readiumBusyForJump, busy == weakModel\?\.hisJumpsMadeForTest \{$",
    "        if let busy = weakModel?.hisJumpsMadeForTest, TrialCmd.refused.contains(busy) || LaunchOptions.readiumBusyForJump == busy {")
# The slip can be shown at either edge when asked for.
sub(M, r"^    private func showSlip\(_ new: SyncSlip, kind: SlipKind\) \{$", "    func showSlip(_ new: SyncSlip, kind: SlipKind) {")
open("Gatefold/App/TrialHooks.swift", "w").write(open(os.path.join(here, "TrialHooks.swift")).read())
subprocess.run([sys.executable, "-I", os.path.join(here, "books.py"), "Gatefold/Resources/SampleBooks"], check=True)
