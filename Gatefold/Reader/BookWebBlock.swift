import WebKit

/// Keeps a book's pages from asking the web for anything (gatefold#1192). An image, a font or a stylesheet on a server
/// tells that server when the book is open and, roughly, where he is in it. A book's own files never come this way: they
/// are answered on Readium's own scheme. A web link he taps still opens outside the app.
@MainActor
enum BookWebBlock {
    static let rules = """
    [{"trigger": {"url-filter": "^https?://"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^wss?://"}, "action": {"type": "block"}}]
    """

    private static var list: WKContentRuleList?
    private static var compiling: Task<WKContentRuleList?, Never>?

    /// Compiles the rules, once per launch. Every open waits for it before a page of the book is made, and starts it
    /// beside the parse, so the wait is the longer of the two. Rules that don't compile are tried again at the next
    /// open: the book still opens.
    static func ready() async {
        if list != nil { return }
        let task = compiling ?? Task {
            do {
                return try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "book-loads-nothing-from-the-web", encodedContentRuleList: rules)
            } catch {
                readerLog.error("web block: the rules didn't compile (\(error.localizedDescription, privacy: .public)); this book's pages can ask the web")
                return nil
            }
        }
        compiling = task
        list = await task.value
        compiling = nil
    }

    /// Before a page's first load. A web view handed on from another book has the rules already; the same list added
    /// again replaces itself.
    static func guardPage(_ content: WKUserContentController) {
        guard let list else {
            readerLog.error("web block: a page made before the rules were ready")
            return
        }
        content.add(list)
    }
}
