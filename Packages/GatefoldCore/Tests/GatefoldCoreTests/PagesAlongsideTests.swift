import Testing
@testable import GatefoldCore

/// A fixed-layout book's two pages are two files, and the navigator names the left one (gatefold#75).
@Suite struct PagesAlongsideTests {
    private func anchor(_ href: String, _ progression: Double = 0, _ text: String? = nil) -> ReadingAnchor {
        ReadingAnchor(href: href, progression: progression, text: text)
    }

    @Test func aPageBesideTheNamedOneIsOnScreen() {
        let pair = VisibleRange(href: "page4", start: 0, end: 1, alongside: ["page5"])
        #expect(pair.contains(anchor("page5")))
        #expect(pair.contains(anchor("page5", 0.6, "A teal lamp")))
        #expect(pair.contains(anchor("page4", 0.9)))
        #expect(!pair.contains(anchor("page6")))
        #expect(pair.verdict(for: anchor("page5", 0, "A teal lamp")) == .visible)
        #expect(pair.verdict(for: anchor("page6", 0, "A blue bicycle")) == .lost)
    }

    @Test func aRangeWithNothingBesideItIsAsBefore() {
        let page = VisibleRange(href: "chapter", start: 0.2, end: 0.3)
        #expect(page.alongside.isEmpty)
        #expect(!page.contains(anchor("next")))
        #expect(!page.contains(anchor("chapter", 0.4)))
        #expect(page.contains(anchor("chapter", 0.25)))
        #expect(page.verdict(for: anchor("next", 0, "Words")) == .lost)
    }
}
