"""Adds the same test-only hooks to either commit. Fails if an anchor isn't there exactly once."""
import re, sys
def sub(path, pattern, new):
    s = open(path).read()
    s2, n = re.subn(pattern, lambda m: new.replace("@@", m.group(0)), s, flags=re.M)
    assert n == 1, f"{path}: {pattern!r} matched {n} times"
    open(path, "w").write(s2)

# A slow read of the chapter as a turn's place is saved, and a crash (SIGKILL, no leave) while it is still being read.
sub("Gatefold/Reader/ReaderModel.swift",
    r"^            let exact = await mapper\?\.position\(for: BookLocation\(here\), at: now\)$",
    '''            if LaunchOptions.isUITest, lastTurnMove == keeping {
                let slow = UserDefaults.standard.double(forKey: "TrialSlowRead"), kill9 = UserDefaults.standard.double(forKey: "TrialKillAfter")
                if kill9 > 0 {
                    readerLog.notice("TRIAL: a turn's place is being saved; killed in \\(kill9, privacy: .public) s; the chapter's read takes \\(slow, privacy: .public) s more")
                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + kill9) { kill(getpid(), SIGKILL) }
                }
                if slow > 0 { try? await Task.sleep(for: .seconds(slow)) }
            }
@@''')
# The other device's place arrives as a chapter that never placed is being loaded again.
sub("Gatefold/Reader/ReaderHostController.swift",
    r'^        markForTest\("reader\.neverPlaced", "reloading \\\(file\)"\)$', "@@\n        TrialHook.reloading = true")
sub("Gatefold/App/AppModel.swift", r"^                try\? await Task\.sleep\(for: \.seconds\(after\)\)$",
    '''@@
                if defaults.bool(forKey: "TrialRemoteOnReload") { while !TrialHook.reloading { try? await Task.sleep(for: .milliseconds(20)) } }''')
open("Gatefold/Design/Design.swift", "a").write("\n@MainActor enum TrialHook { static var reloading = false }\n")
# Whether the book had finished opening when the iPad was turned.
sub("GatefoldUITests/ReopenPictureTurnUITests.swift", r"^        let asked = Date\(\)$",
    '        print("TRIAL turn attempt \\(attempt): page ready before the turn: \\(value("reader.pageReady"))")\n@@')
