import GatefoldCore
import Foundation
import ReadiumShared

/// JavaScript run in the book's web view. Readium's own first-visible locator returns a whole block
/// element, whose start is often on the previous page (the drift in Readium #645). These helpers find
/// the first *character* on screen instead, and the text that's visible, so the anchor is exact.
enum ReaderJS {
    /// UI tests only (`readAnchor`'s "anchor numbers"): the page's width, offset and screen width, and whether
    /// Readium's virtual column is in it. Numbers only, never the page's words.
    static let whereThePageStands = """
    JSON.stringify([document.scrollingElement.scrollWidth, window.scrollX, window.innerWidth, \
    !!document.getElementById('readium-virtual-page')])
    """

    /// Our helpers, installed on each page once; in a UI test that asks, `lateSelection` before them. Never a `$` straight
    /// before a `{` in a script: Readium sends a fixed-layout page its scripts inside a JavaScript template, where that
    /// is a placeholder, and none of our helpers ran on such a page (gatefold#75).
    static let install = LaunchOptions.lateSelectionMs.map { lateSelection(ms: $0) + helpers } ?? helpers

    /// UI tests only: Readium's script hears the page's selection change `ms` late, or with 0 never, so a long press's
    /// lift reaches it as a finger's lift, not a cancel. On a loaded runner the selection came after the lift: its press
    /// selected "Saintsbury" and was taken for a tap too (gatefold run 46503733158, job 142148737682). With 0 the
    /// selection is suppressed, not delayed: Readium never knows of it.
    static func lateSelection(ms: Int) -> String {
        #"""
        (function () {
          if (window.gatefoldLateSelection) { return; }
          window.gatefoldLateSelection = true;
          const late = \#(ms);
          let passing = false;
          window.addEventListener("selectionchange", function (e) {
            if (passing) { return; }
            e.stopImmediatePropagation();
            if (late > 0) {
              setTimeout(function () {
                passing = true;
                document.dispatchEvent(new Event("selectionchange"));
                passing = false;
              }, late);
            }
          }, true);
        })();
        """#
    }

    /// How a long press at (`x`, `y`) in the page's viewport ended: "selected" if the page holds a selection,
    /// "dropped" if it holds none and the press was on words, else "offWords". Nothing about the words leaves the page.
    static func pressEnding(x: CGFloat, y: CGFloat) -> String {
        #"""
        (function (x, y) {
          const s = window.getSelection();
          if (s && !s.isCollapsed && String(s).trim()) { return "selected"; }
          const r = document.caretRangeFromPoint(x, y);
          if (!r || !r.startContainer || r.startContainer.nodeType !== Node.TEXT_NODE) { return "offWords"; }
          const t = r.startContainer.textContent || "", i = r.startOffset;
          return /\S/.test(t.slice(Math.max(0, i - 1), i + 1)) ? "dropped" : "offWords";
        })(\#(Double(x)), \#(Double(y)))
        """#
    }

    /// A dropped long press's recovery (`RecoveredPress`): selects the word at (`x`, `y`) in the page's viewport and
    /// returns it with its rect, as JSON `{"w": word, "r": [x, y, width, height]}`, or "" when no word is there. The
    /// word is the one Intl.Segmenter finds around the caret's offset, or failing that the run of letters and digits
    /// there. Once the page's selection is anything else, the page says so (`RecoveredPress.goneMessage`), once. With
    /// `clickToCome` (a press WebKit dropped, whose own click WebKit sends just after), the first mousedown within
    /// `RecoveredPress.ownClickWindow` and `RecoveredPress.ownClickRadius` of the press is that click, and doesn't clear
    /// the word.
    static func selectWord(x: CGFloat, y: CGFloat, clickToCome: Bool) -> String {
        #"""
        (function (x, y) {
          const r = document.caretRangeFromPoint(x, y);
          if (!r || !r.startContainer || r.startContainer.nodeType !== Node.TEXT_NODE) { return ""; }
          const node = r.startContainer, text = node.textContent || "", i = r.startOffset;
          const letter = /[\p{L}\p{N}]/u;
          let segs = null;
          if (window.Intl && Intl.Segmenter) {
            segs = Array.from(new Intl.Segmenter(document.documentElement.lang || undefined, { granularity: "word" }).segment(text));
          }
          function wordAt(k) {
            if (k < 0 || k >= text.length) { return null; }
            if (segs) {
              const s = segs.find((s) => s.index <= k && k < s.index + s.segment.length);
              return s && s.isWordLike ? [s.index, s.index + s.segment.length] : null;
            }
            if (!letter.test(text[k])) { return null; }
            let a = k, b = k + 1;
            while (a > 0 && letter.test(text[a - 1])) { a--; }
            while (b < text.length && letter.test(text[b])) { b++; }
            return [a, b];
          }
          const at = wordAt(i) || wordAt(i - 1);
          if (!at) { return ""; }
          const range = document.createRange();
          range.setStart(node, at[0]);
          range.setEnd(node, at[1]);
          const sel = window.getSelection();
          sel.removeAllRanges();
          sel.addRange(range);
          window.gatefoldRecovered = { node: node, start: at[0], end: at[1] };
          // WebKit sends a press it dropped as a tap, just after the word is selected (10-42 ms, probe run 47177731474),
          // and that click's mousedown would clear the word: the first mousedown in the window, at the press, is kept off.
          window.gatefoldRecoveredClick = \#(clickToCome ? "true" : "false") ? { at: performance.now(), x: x, y: y } : null;
          if (!window.gatefoldRecoveredClickWatch) {
            window.gatefoldRecoveredClickWatch = true;
            document.addEventListener("mousedown", function (e) {
              const c = window.gatefoldRecoveredClick;
              window.gatefoldRecoveredClick = null;
              const near = \#(Double(RecoveredPress.ownClickRadius));
              if (c && performance.now() - c.at <= \#(Int(RecoveredPress.ownClickWindow * 1000))
                  && Math.abs(e.clientX - c.x) <= near && Math.abs(e.clientY - c.y) <= near) { e.preventDefault(); }
            }, true);
          }
          if (!window.gatefoldRecoveredWatch) {
            window.gatefoldRecoveredWatch = true;
            document.addEventListener("selectionchange", function () {
              const g = window.gatefoldRecovered;
              if (!g) { return; }
              const s = window.getSelection();
              const now = s && s.rangeCount === 1 ? s.getRangeAt(0) : null;
              if (now && now.startContainer === g.node && now.startOffset === g.start
                  && now.endContainer === g.node && now.endOffset === g.end) { return; }
              window.gatefoldRecovered = null;
              const h = window.webkit && webkit.messageHandlers && webkit.messageHandlers.\#(RecoveredPress.goneMessage);
              if (h) { h.postMessage(0); }
            });
          }
          const b = range.getBoundingClientRect();
          return JSON.stringify({ w: String(range), r: [b.left, b.top, b.width, b.height] });
        })(\#(Double(x)), \#(Double(y)))
        """#
    }

    /// A recovered press's selection (`selectWord`), cleared if the page's selection is still that word; anything else
    /// selected since is left alone.
    static let clearRecovered = #"""
    (function () {
      const g = window.gatefoldRecovered;
      window.gatefoldRecovered = null;
      if (!g) { return false; }
      const s = window.getSelection();
      const now = s && s.rangeCount === 1 ? s.getRangeAt(0) : null;
      if (!now || now.startContainer !== g.node || now.startOffset !== g.start || now.endContainer !== g.node
          || now.endOffset !== g.end) { return false; }
      s.removeAllRanges();
      return true;
    })()
    """#

    static let helpers = #"""
    (function () {
      if (window.gatefold) { return true; }
      const norm = (s) => (s || "").replace(/\s+/g, " ").trim();
      function rightToLeft() {
        return [document.documentElement, document.body].some(function (el) { return getComputedStyle(el).direction === "rtl"; });
      }
      // How far into the chapter's columns `rect` starts: from its first page's outer edge, which is the right one in a
      // right-to-left book, where `scrollLeft` runs below zero (anyhoo#869).
      function alongColumns(rect) {
        const into = Math.abs(document.scrollingElement.scrollLeft);
        return into + (rightToLeft() ? window.innerWidth - rect.right : rect.left);
      }
      // The column break (`pinToTop`, `pinPage`) that parts `el` from its first words, or null when none does. Such a break
      // starts the page those words are on, while the box of `el` still starts on the page before (anyhoo#1601). Within a
      // heading, a picture and its caption aren't its words (`caret`); anywhere else, a picture before the break keeps the
      // start, and so does an `el` that is the picture or the caption.
      function brokenOff(el) {
        const pin = document.getElementById("gatefold-pin");
        if (!pin || !(el.compareDocumentPosition(pin) & Node.DOCUMENT_POSITION_FOLLOWING)) { return null; }
        const before = document.createRange();
        before.setStartBefore(el);
        before.setEndBefore(pin);
        const pictures = "img, svg, video, audio, canvas, object, table, hr, math";
        const heading = el.closest("h1, h2, h3, h4, h5, h6");
        const ofTitle = heading && heading.contains(pin)
          && (el.contains(pin) || !(norm(el.textContent) || el.matches(pictures) || el.querySelector(pictures)));
        if (!ofTitle && norm(before.toString())) { return null; }
        const parted = before.cloneContents();
        if (ofTitle) {
          parted.querySelectorAll("figure, figcaption, .caption, .figcenter, .figleft, .figright, .pagenum, " + pictures).forEach(function (e) { e.remove(); });
        }
        return norm(parted.textContent) || parted.querySelector(pictures) ? null : pin;
      }
      function caret(x, y) {
        const r = document.caretRangeFromPoint(x, y);
        if (!r || !r.startContainer || r.startContainer.nodeType !== Node.TEXT_NODE) { return null; }
        if (!norm(r.startContainer.textContent)) { return null; }
        // A picture's caption floats with the picture, which a reflow can push to a later page:
        // the place is the running text.
        const el = r.startContainer.parentElement;
        if (el && el.closest("figure, figcaption, .caption, .figcenter, .figleft, .figright, .pagenum")) { return null; }
        return r;
      }
      // Two pages on screen. The reader sets the count where it lays a page out, but a chapter's own web
      // view (a turn or jump into it) can run before it has: then the layout says, from its columns.
      function twoPages() {
        if (window.gatefoldColumns) { return window.gatefoldColumns === 2; }
        const cs = getComputedStyle(document.documentElement);
        const count = parseInt(cs.columnCount, 10), width = parseFloat(cs.columnWidth);
        // Readium sets the count (1 or 2); a width alone counts only when the count is left to it.
        if (!isNaN(count)) { return count === 2; }
        return width > 0 && width <= window.innerWidth / 2 + 1;
      }
      // Scan a column from its top-left for the first character.
      function first(x0, x1) {
        const h = window.innerHeight;
        for (let y = 6; y < h - 6; y += 10) {
          for (let x = x0 + 4; x < x1 - 4; x += 14) {
            const r = caret(x, y);
            if (r) { return r; }
          }
        }
        return null;
      }
      // And from the bottom-right for the last.
      function last(x0, x1) {
        const h = window.innerHeight;
        for (let y = h - 6; y > 6; y -= 10) {
          for (let x = x1 - 4; x > x0 + 4; x -= 14) {
            const r = caret(x, y);
            if (r) { return r; }
          }
        }
        return null;
      }
      // The last heading at or before a node: the chapter the reader is actually in.
      function headingBefore(node) {
        let found = null;
        for (const h of document.querySelectorAll("h1,h2,h3,h4")) {
          if (h.contains(node) || (h.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING)) { found = h; } else { break; }
        }
        // Illustrated editions put the picture's caption inside the heading; keep only the heading's own words.
        let t = "";
        if (found) {
          const copy = found.cloneNode(true);
          copy.querySelectorAll(".caption, figcaption, img, svg, sup, .pagenum").forEach(function (e) { e.remove(); });
          t = norm(copy.textContent);
        }
        return t && t.length <= 80 ? t : null;
      }
      // Of the contents' anchors (element ids) in this file, the last one at or above `node`.
      function contentsBefore(node, ids) {
        let found = null;
        for (const id of ids || []) {
          const el = document.getElementById(id);
          if (!el) { continue; }
          const above = el.contains(node) || (el.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING);
          if (above && (!found || (found.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING))) { found = el; }
        }
        return found ? found.id : null;
      }
      // Where the first word of a page that starts at `offset` in text node `node` begins, its left edge at `x0`.
      function firstWordAt(node, offset, x0) {
        const text = node.textContent;
        let start = offset;
        while (start > 0 && !/\s/.test(text[start - 1])) { start--; }
        // A word hyphenated across the page turn ("her Lady-" | "ship would"): its start is on the
        // page before, and a place there reopens a page early. The place is the page's first whole word.
        if (start < offset) {
          const head = document.createRange();
          head.setStart(node, start);
          head.setEnd(node, start + 1);
          const at = head.getBoundingClientRect();
          if (at.right <= x0 + 1 || at.bottom <= 0) {
            let next = offset;
            while (next < text.length && !/\s/.test(text[next])) { next++; }
            while (next < text.length && /\s/.test(text[next])) { next++; }
            start = next < text.length ? next : offset;
          }
        }
        return start;
      }
      // The words from `offset` in text node `node` on, for a page whose left edge is at `x0` (`anchor`, `screenWords`).
      function wordsAt(node, offset, x0, ids) {
        const text = node.textContent, start = firstWordAt(node, offset, x0);
        let highlight = text.substr(start, 64);
        // The page's words run on past this text node (a quotation mark before "<i>Plover</i>"): a
        // mark alone matches the chapter's first quotation, pages back. Take the words that follow,
        // within his paragraph: the next one's words would be glued on ("bank.Marrow").
        if (highlight.length < 64) {
          const blockOf = (n) => {
            let e = n.parentElement;
            while (e && e !== document.body && getComputedStyle(e).display.startsWith('inline')) { e = e.parentElement; }
            return e;
          };
          const block = blockOf(node);
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          walker.currentNode = node;
          while (highlight.length < 64 && walker.nextNode()) {
            if (blockOf(walker.currentNode) !== block) { break; }
            highlight += walker.currentNode.data;
          }
          highlight = highlight.substr(0, 64);
        }
        if (!norm(highlight)) { return null; }
        return { highlight: highlight, before: text.substr(Math.max(0, start - 32), Math.min(32, start)), heading: headingBefore(node), contents: contentsBefore(node, ids) };
      }
      window.gatefold = {
        // The first visible words of the column starting at fraction `fx` of the viewport, and the
        // contents anchor (of `ids`) above them.
        anchor: function (fx, ids) {
          const w = window.innerWidth;
          const two = twoPages();
          const r = fx ? first(w / 2, w) : first(0, two ? w / 2 : w);
          if (!r) { return null; }
          return wordsAt(r.startContainer, r.startOffset, fx ? w / 2 : 0, ids);
        },
        // The first words of the screen a turn reaches from here (`dx` 1 forward, -1 back), read in this
        // layout before the turn moves: the characters laid out a screen's width to the right (or left).
        // As `anchor`, past the tail of a word broken across the turn. Null when that screen is in another
        // chapter (this one ends, or starts, here). Its start in the chapter as `pageRange` gives it.
        screenWords: function (dx, ids) {
          if (document.readyState !== "complete") { return null; }
          const se = document.scrollingElement, w = window.innerWidth;
          // Right to left, the screens run the other way: not read, as before.
          if (se.scrollWidth <= w + 1 || rightToLeft()) { return null; }
          const x0 = dx * w;
          const lead = (n, i) => { const c = document.createRange(); c.setStart(n, i); c.setEnd(n, i + 1); return c.getClientRects()[0]; };
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          while (walker.nextNode()) {
            const node = walker.currentNode, text = node.data;
            if (!norm(text)) { continue; }
            const el = node.parentElement;
            if (el && el.closest("figure, figcaption, .caption, .figcenter, .figleft, .figright, .pagenum")) { continue; }
            const whole = document.createRange();
            whole.selectNodeContents(node);
            const rects = whole.getClientRects();
            if (!rects.length || rects[rects.length - 1].right <= x0 + 1) { continue; }
            for (let i = 0; i < text.length; i++) {
              if (/\s/.test(text[i])) { continue; }
              const at = lead(node, i);
              if (!at || at.left < x0 - 1) { continue; }
              if (at.left >= x0 + w - 1) { return null; }
              const found = wordsAt(node, i, x0, ids);
              if (!found) { return null; }
              found.s = Math.max(0, (Math.abs(se.scrollLeft) + x0 - 2) / se.scrollWidth);
              found.w = w;
              found.doc = location.pathname;
              return JSON.stringify(found);
            }
          }
          return null;
        },
        // The page on screen as one read of the web view, for a jump's landing (`JumpLanding`): where it
        // starts and ends in its document, as progressions, and which document that is. The start sits
        // two pixels early: Readium adds a pixel before rounding a jump down to its page, so a place
        // within a pixel of a page's end opens the next page. Right-to-left scrolls
        // count from the right, so the offset is taken whole. Null until the document has loaded.
        pageRange: function () {
          if (document.readyState !== "complete") { return null; }
          const se = document.scrollingElement;
          var s = 0, e = 1;
          if (se.scrollWidth > window.innerWidth + 1) {
            const l = Math.abs(se.scrollLeft);
            s = Math.max(0, (l - 2) / se.scrollWidth); e = Math.min(1, (l + window.innerWidth) / se.scrollWidth);
          } else if (se.scrollHeight > window.innerHeight + 1) {
            const t = se.scrollTop;
            s = Math.max(0, (t - 2) / se.scrollHeight); e = Math.min(1, (t + window.innerHeight) / se.scrollHeight);
          }
          return JSON.stringify({ s: s, e: e, doc: location.pathname });
        },
        // The start of the page Readium's script moves it to, null when it stands on one: the page it is partly on, or the
        // last one once that is partly in view (`isInsideTheLastScreen`, left to right only).
        pageStartBehind: function () {
          const se = document.scrollingElement, v = se.clientWidth, x = Math.abs(se.scrollLeft);
          if (document.readyState !== "complete" || !v || se.scrollWidth <= v + 1) { return null; }
          const page = Math.floor((x + 2) / v) * v, last = se.scrollWidth - v;
          if (Math.abs(x - page) <= 2) { return null; }
          return !rightToLeft() && x > last - v ? Math.floor((last + 2) / v) * v : page;
        },
        pageItBeganIn: function () {
          const se = document.scrollingElement, page = this.pageStartBehind();
          if (page === null) { return null; }
          return JSON.stringify({ s: Math.max(0, (page - 2) / se.scrollWidth),
                                  e: Math.min(1, (page + se.clientWidth) / se.scrollWidth), doc: location.pathname });
        },
        standOnAPage: function () {
          const se = document.scrollingElement, page = this.pageStartBehind();
          if (page === null) { return 0; }
          se.scrollLeft = se.scrollLeft < 0 ? -page : page;
          return 1;
        },
        // Where the page ends in the resource, as a progression (paginated and scrolled).
        pageEnd: function () {
          const se = document.scrollingElement;
          if (se.scrollWidth > window.innerWidth + 1) { return Math.min(1, (Math.abs(se.scrollLeft) + window.innerWidth) / se.scrollWidth); }
          if (se.scrollHeight > window.innerHeight + 1) { return Math.min(1, (se.scrollTop + window.innerHeight) / se.scrollHeight); }
          return 1;
        },
        // The chapter's columns and the screen's place in them, for page numbers (`ScreenPageGeometry`).
        // `ids`: the contents' anchors in this chapter, to say where each starts (`chapterStarts`). `owned`: the contents
        // also list the file itself, so its first words are that entry's.
        geometry: function (ids, owned) {
          const se = document.scrollingElement;
          return JSON.stringify({ w: se.scrollWidth, l: Math.abs(se.scrollLeft), v: window.innerWidth,
            verso: !!document.getElementById("gatefold-verso"), pinned: !!document.getElementById("gatefold-pin"),
            // Which chapter these columns are: the navigator's location can move on before its web view does.
            doc: location.pathname, starts: ids ? this.chapterStarts(ids, owned) : undefined });
        },
        // How far along the columns each of `ids` starts, and how far the last words before it are (null when none are):
        // `{id: [at, after, earliest, afterEarliest]}`. A chapter starts at the first of its opening (a label, a number, a
        // marked epigraph, a picture), wherever its own anchor is: that can be an empty one at the foot of the page before,
        // or stand on the title under the label. The last two are the same for the earliest it can start, and null when the
        // book shows where it does: a quotation, or a few words since the file or a page the book itself starts, can end
        // the chapter before or open this one. An id that isn't here is left out.
        chapterStarts: function (ids, owned) {
          const apart = "figure, figcaption, .caption, .figcenter, .figleft, .figright, .pagenum";
          const pictures = "img, svg, video, canvas, object, math";
          const openings = "header, hgroup, [class*=epigraph i], [*|type~=epigraph]";
          const chapterBox = "[class~=chapter i], [*|type~=chapter], [role=doc-chapter]";
          const labelLength = 80, labels = 3, leadLength = 2000;
          const startsPage = /^(page|column|always|left|right|recto|verso)$/;
          const range = document.createRange(), found = {};
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
          const drawn = function (what) {
            return Array.from(what.getClientRects()).find(function (r) { return r.width || r.height; }) || null;
          };
          const letter = function (node, last) {
            const at = node.data.search(last ? /\S\s*$/ : /\S/);
            if (at < 0) { return null; }
            range.setStart(node, at);
            range.setEnd(node, at + 1);
            return drawn(range);
          };
          const isText = function (node) { return node.nodeType === Node.TEXT_NODE; };
          // Where a node's words or picture are drawn; null for a printed page's number and anything else.
          const place = function (node, last) {
            if (isText(node)) { return node.parentElement.closest(".pagenum") ? null : letter(node, last); }
            return node.matches(pictures) && !(node.parentElement && node.parentElement.closest("svg")) ? drawn(node) : null;
          };
          const follows = function (node, other) { return !!(other.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING); };
          const blockOf = function (node) {
            let block = node.parentElement;
            while (block.parentElement && block !== document.body && /^(inline|contents|ruby)/.test(getComputedStyle(block).display)) { block = block.parentElement; }
            return block;
          };
          // Why a block is a label: its words say so (2), or only that it is centred (1), as a closing line can be. 0: it isn't.
          const isLabel = function (block) {
            const words = norm(block.textContent);
            if (block === document.body) { return 0; }
            if (/^\W*(this is the )?(end of|start: full license).{0,40}gutenberg/i.test(words)) { return 2; }
            if (words.length > labelLength) { return 0; }
            if (block.closest("h1, h2, h3, h4, h5, h6")) { return 2; }
            if (/^((chapter|letter|book|part|volume|stave|canto)\s+(the\s+)?)?([ivxlcdm]+|\d+)\.?$/i.test(words) || /^chapter\b.{0,30}$/i.test(words)) { return 2; }
            // "Part of him knew it." is a sentence: prose ends its sentences, and a label in small letters doesn't.
            if (/[.!?…,;:"”'’]$/.test(words) && /\p{Ll}/u.test(words)) { return 0; }
            return /^(letter|book|part|volume|stave|canto)\b/i.test(words) ? 2 : /center/.test(getComputedStyle(block).textAlign) ? 1 : 0;
          };
          const startsOwnPage = function (node) { return !isText(node) && startsPage.test(getComputedStyle(node).breakBefore); };
          // Whether a page starts between `opens` and what is before it, on meeting `node` on the way back.
          const breaksAt = function (node, opens) {
            if (!place(node, false)) {
              if (startsOwnPage(node)) { return true; }
              if (isText(node) || norm(node.textContent)) { return false; }
            }
            for (let up = isText(node) ? node.parentElement : node; up && !up.contains(opens); up = up.parentElement) {
              if (startsPage.test(getComputedStyle(up).breakAfter)) { return true; }
            }
            return false;
          };
          const breaksBetween = function (opens, before) {
            if (startsOwnPage(opens)) { return true; }
            walker.currentNode = opens;
            for (let n = walker.previousNode(); n; n = walker.previousNode()) {
              if (breaksAt(n, opens)) { return true; }
              if (n === before) { return false; }
              if (place(n, false)) {
                opens = n;
                if (startsOwnPage(n)) { return true; }
              }
            }
            return false;
          };

          // Whether all from `opens` to `node` is on one page, each under the last: what didn't fit starts a page higher up.
          const sharesPage = function (opens, node) {
            if (breaksBetween(node, opens)) { return false; }
            const screen = function (rect) { return Math.floor(alongColumns(rect) / window.innerWidth); };
            let above = place(opens, false), block = blockOf(opens);
            walker.currentNode = opens;
            for (let n = walker.nextNode(); n; n = walker.nextNode()) {
              const rect = place(n, false);
              if (rect) {
                if (screen(rect) !== screen(above) || (blockOf(n) !== block && rect.top < above.bottom - 1)) { return false; }
                above = rect;
                block = blockOf(n);
              }
              if (n === node) { break; }
            }
            return true;
          };

          const places = ids.map(function (id) { return { id: id, el: document.getElementById(id) || document.getElementsByName(id)[0] }; })
            .filter(function (p) { return p.el && document.body.contains(p.el); })
            .sort(function (a, b) { return a.el === b.el ? 0 : follows(b.el, a.el) ? -1 : 1; });
          let last = null;
          places.forEach(function (p) {
            const el = p.el;
            walker.currentNode = el;
            let node = el, at = null;
            do { at = place(node, false); } while (!at && (node = walker.nextNode()));
            if (!at) {
              if (drawn(el)) { found[p.id] = [alongColumns(drawn(el)), null, null, null]; }
              return;
            }
            // Two anchors with nothing between them start together.
            if (last && last.node === node) { found[p.id] = found[last.id]; return; }
            const own = node;
            let first = node;

            // All of the box the book marks as this chapter, when no other chapter is in it.
            const box = el.closest(chapterBox) || (own.nodeType === Node.TEXT_NODE ? own.parentElement : own).closest(chapterBox);
            if (box && box !== document.body && !(last && (box.contains(last.el) || box.contains(last.node)))) {
              walker.currentNode = own;
              for (let n = walker.previousNode(); n && box.contains(n); n = walker.previousNode()) { if (place(n, false)) { first = n; } }
            }

            // Then the labels and pictures right above that, up to the running text before.
            // `sure`: the first of what is surely its own, once a picture or a centred line above it is taken too.
            let before = null, above = null, taken = 0, sure = null;
            walker.currentNode = first;
            while (!before && (node = walker.previousNode())) {
              if (!place(node, true)) { continue; }
              const passed = last && !follows(node, last.node);
              if (!isText(node) || node.parentElement.closest(apart) || node.parentElement.closest(openings)) {
                if (passed) { continue; }
                const inOpening = node.parentElement.closest(openings + ", h1, h2, h3, h4, h5, h6");
                sure = inOpening ? null : sure || first;
                first = node;
                continue;
              }
              const block = blockOf(node);
              if (passed || taken === labels || block.contains(own) || (last && block.contains(last.node)) || !isLabel(block)) {
                before = place(node, true);
                above = node;
                continue;
              }
              taken += 1;
              if (isLabel(block) === 2) { sure = null; } else { sure = sure || first; }
              first = node;
              for (let n = walker.previousNode(); n && block.contains(n); n = walker.previousNode()) { if (place(n, false)) { first = n; } }
              walker.currentNode = first;
            }
            // The words at the top of a file the contents list by itself are that entry's, label or not.
            if (owned && !last && !before && first !== own) {
              walker.currentNode = own;
              while (!before && (node = walker.previousNode())) { before = place(node, true); }
              first = own;
              sure = null;
            }
            // The earliest it can start, up to the last chapter's own first words.
            let early = null, afterEarly = null, quoted = false;
            const top = first;
            // A picture or a centred line can end the last chapter, unless the file starts with it on the title's own page.
            if (sure && (above || last || !sharesPage(first, sure))) {
              early = first;
              first = sure;
              before = null;
              walker.currentNode = first;
              while (!before && (node = walker.previousNode())) { before = place(node, true); }
            }
            if (above && !(owned && !last)) {
              const quote = above.parentElement.closest("blockquote");
              let length = 0, opens = null;
              walker.currentNode = top;
              while (length <= leadLength && (node = walker.previousNode())) {
                const passed = last && (node === last.node || !follows(node, last.node));
                if (opens && quote && !quoted && (passed || !quote.contains(node))) { early = opens; quoted = true; }
                if (passed) { break; }
                if (opens && breaksAt(node, opens)) { early = opens; break; }
                if (!place(node, false)) { continue; }
                opens = node;
                if (startsOwnPage(node)) { early = node; break; }
                if (isText(node)) { length += norm(node.data).length; }
              }
              if (!node && !last) { early = opens; }
            }
            if (early) {
              walker.currentNode = early;
              while (!afterEarly && (node = walker.previousNode())) { afterEarly = place(node, true); }
            }
            found[p.id] = [alongColumns(place(first, false)), before ? alongColumns(before) : null,
              early ? alongColumns(place(early, false)) : null, afterEarly ? alongColumns(afterEarly) : null];
            last = { id: p.id, el: el, node: own };
          });
          return found;
        },
        // Where words are in this resource, as the progression that puts their page on screen
        // (paginated). Whitespace may differ from the book file's, so words match across any run of it.
        progressionOf: function (quote) {
          const words = norm(quote).split(" ").slice(0, 8).map(function (w) { return w.replace(/[.*+?^{}$()|[\]\\]/g, "\\$&"); });
          if (!words.length || !words[0]) { return null; }
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = []; let text = "";
          while (walker.nextNode()) { nodes.push([walker.currentNode, text.length]); text += walker.currentNode.data; }
          const m = new RegExp(words.join("\\s+")).exec(text);
          if (!m) { return null; }
          for (const [node, start] of nodes) {
            if (start + node.data.length <= m.index) { continue; }
            const range = document.createRange();
            const offset = m.index - start;
            range.setStart(node, offset);
            range.setEnd(node, Math.min(node.data.length, offset + 1));
            const se = document.scrollingElement, rect = range.getBoundingClientRect();
            if (se.scrollWidth <= window.innerWidth + 1) { return Math.max(0, Math.min(1, (rect.top + se.scrollTop) / se.scrollHeight)); }
            return Math.max(0, Math.min(1, alongColumns(rect) / se.scrollWidth));
          }
          return null;
        },
        // Every place `quote` starts at in this resource, as `progressionOf`'s first one; null until the page has loaded.
        progressionsOf: function (quote) {
          if (document.readyState !== "complete") { return null; }
          const words = norm(quote).split(" ").slice(0, 8).map(function (w) { return w.replace(/[.*+?^{}$()|[\]\\]/g, "\\$&"); });
          if (!words.length || !words[0]) { return null; }
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = []; let text = "";
          while (walker.nextNode()) { nodes.push([walker.currentNode, text.length]); text += walker.currentNode.data; }
          const se = document.scrollingElement, across = se.scrollWidth > window.innerWidth + 1;
          const all = new RegExp(words.join("\\s+"), "g"), found = [];
          let m, n = 0;
          while ((m = all.exec(text)) && found.length < 200) {
            // Looked for again from the next letter: two of them can overlap.
            all.lastIndex = m.index + 1;
            while (nodes[n][1] + nodes[n][0].data.length <= m.index) { n += 1; }
            const range = document.createRange(), offset = m.index - nodes[n][1];
            range.setStart(nodes[n][0], offset);
            range.setEnd(nodes[n][0], offset + 1);
            const rect = range.getBoundingClientRect();
            if (!rect.width && !rect.height) { continue; }
            const at = across ? alongColumns(rect) / se.scrollWidth : (rect.top + se.scrollTop) / se.scrollHeight;
            found.push(Math.max(0, Math.min(1, at)));
          }
          return found;
        },
        // Where the element `id` (or old-style `name`) starts in this resource, as the progression that
        // puts its page on screen (paginated). Null until the resource has loaded and is laid out in
        // columns (a long file still one screen wide would give a place in the wrong layout); -1 once it
        // is, and there is no such element, or it isn't drawn (`display: none`): its box reads 0 wherever the page
        // is, so it would name whatever page is on screen.
        progressionOfId: function (id) {
          if (document.readyState !== "complete") { return null; }
          const se = document.scrollingElement;
          const columns = se.scrollWidth > window.innerWidth + 1;
          if (!columns && se.scrollHeight > window.innerHeight + 1) { return null; }
          const el = document.getElementById(id) || document.getElementsByName(id)[0];
          if (!el || !el.getClientRects().length) { return -1; }
          // Not in columns: only an element on the first screen is at the file's start. One past it is a
          // file not laid out yet (CI, run 42852464361: a jump took 0 for an anchor 0.79 into its file).
          if (!columns) {
            const r = el.getBoundingClientRect();
            const onScreen = r.width + r.height > 0 && r.right > 0 && r.bottom > 0 && r.left < window.innerWidth && r.top < window.innerHeight;
            return onScreen ? 0 : null;
          }
          return Math.max(0, Math.min(1, alongColumns((brokenOff(el) || el).getBoundingClientRect()) / se.scrollWidth));
        },
        // `progressionOfId`, only when a column break parts the element from its first words, and the file it is in.
        placeAtBreak: function (id) {
          const el = document.getElementById(id) || document.getElementsByName(id)[0];
          const p = el && brokenOff(el) ? this.progressionOfId(id) : null;
          return p === null || p < 0 ? null : { doc: location.pathname, p: p };
        },
        // A place he picked, by its element (`id`) or its words (`highlight`, with some of what stands before and after):
        // `p` as `progressionOfId` gives it, and `words`, the first words there, null when the same words come earlier in
        // the file (they would be found there instead). Of words that come more than once, the ones nearest `near`.
        placePicked: function (spec) {
          const nodes = []; let text = "";
          const all = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          while (all.nextNode()) { nodes.push([all.currentNode, text.length]); text += all.currentNode.data; }
          const firstWords = function (from) {
            let tried = 0;
            for (let i = from; i < nodes.length && tried < 3; i++) {
              const [node, start] = nodes[i], offset = node.data.search(/\S/);
              if (offset < 0 || !node.parentElement || !node.parentElement.getClientRects().length) { continue; }
              tried++;
              const found = wordsAt(node, offset, -Infinity, []);
              const at = found ? text.search(pattern(norm(found.highlight).split(" ").slice(0, 8))) : -1;
              if (at >= start && at < start + node.data.length) { return found.highlight; }
            }
            return null;
          };
          const pattern = function (words) {
            return new RegExp(words.map(function (w) { return w.replace(/[.*+?^{}$()|[\]\\]/g, "\\$&"); }).join("\\s+"));
          };
          if (spec.id) {
            const p = window.gatefold.progressionOfId(spec.id);
            if (p === null) { return null; }
            const el = document.getElementById(spec.id) || document.getElementsByName(spec.id)[0];
            const i = p < 0 ? -1 : nodes.findIndex(function (n) {
              return el.contains(n[0]) || (el.compareDocumentPosition(n[0]) & Node.DOCUMENT_POSITION_FOLLOWING);
            });
            return JSON.stringify({ p: p, words: i < 0 ? null : firstWords(i) });
          }
          const se = document.scrollingElement;
          if (document.readyState !== "complete" || se.scrollWidth <= window.innerWidth + 1 && se.scrollHeight > window.innerHeight + 1) { return null; }
          const tokens = function (s) { return norm(s).split(" ").filter(Boolean); };
          const picked = tokens(spec.highlight).slice(0, 12);
          if (!picked.length) { return JSON.stringify({ p: -1, words: null }); }
          const match = pattern(picked).source;
          const places = function (before, after, match) {
            const re = new RegExp((before ? "(" + pattern(tokens(before)).source + "\\s*)" : "()") + match + (after ? "\\s*" + pattern(tokens(after)).source : ""), "g");
            const found = [];
            for (let m = re.exec(text); m; m = re.exec(text)) {
              const at = m.index + m[1].length;
              const i = nodes.findIndex(function (n) { return n[1] + n[0].data.length > at; }), node = nodes[i][0], offset = at - nodes[i][1];
              const range = document.createRange();
              range.setStart(node, offset);
              range.setEnd(node, offset + 1);
              if (!range.getClientRects().length) { continue; }
              const p = se.scrollWidth > window.innerWidth + 1 ? alongColumns(range.getBoundingClientRect()) / se.scrollWidth : 0;
              found.push({ p: Math.max(0, Math.min(1, p)), node: node, offset: offset, at: at });
            }
            return found;
          };
          const whole = tokens(spec.highlight).length <= picked.length;
          let found = places(spec.before, whole ? spec.after : "", match);
          if (!found.length) { found = places("", "", match); }
          // Words picked across two paragraphs, with no space between them in the file.
          if (!found.length) { found = places("", "", match.split("\\s+").join("\\s*")); }
          if (!found.length) { return JSON.stringify({ p: -1, words: null }); }
          const near = found.reduce(function (a, b) { return Math.abs(b.p - spec.near) < Math.abs(a.p - spec.near) ? b : a; });
          const at = wordsAt(near.node, near.offset, -Infinity, []);
          // The match can be one short word: the place's own words run on from it.
          const first = at ? text.search(pattern(norm(at.highlight).split(" ").slice(0, 8))) : -1;
          return JSON.stringify({ p: near.p, words: at && first <= near.at && first > near.at - 40 ? at.highlight : null });
        },
        // Which page of the spread `quote` starts on: 0 left, 1 right, -1 before the spread, 2 after it.
        sideOf: function (quote) {
          const words = norm(quote).split(" ").slice(0, 8).map(function (w) { return w.replace(/[.*+?^{}$()|[\]\\]/g, "\\$&"); });
          if (!words.length || !words[0]) { return null; }
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = []; let text = "";
          while (walker.nextNode()) { nodes.push([walker.currentNode, text.length]); text += walker.currentNode.data; }
          const m = new RegExp(words.join("\\s+")).exec(text);
          if (!m) { return null; }
          for (const [node, start] of nodes) {
            if (start + node.data.length <= m.index) { continue; }
            const range = document.createRange();
            const offset = m.index - start;
            range.setStart(node, offset);
            range.setEnd(node, Math.min(node.data.length, offset + 1));
            const left = range.getBoundingClientRect().left, w = window.innerWidth;
            if (left < 0) { return -1; }
            if (left >= w) { return 2; }
            return left >= w / 2 ? 1 : 0;
          }
          return null;
        },
        // A blank verso before the file's first page, which moves every page one side over, so a
        // spread can keep the reader's sentence on its left page. Returns 1 when the verso is in.
        toggleVerso: function () {
          if (window.parent !== window) { return 0; } // a fixed-layout page is painted in its place
          const old = document.getElementById("gatefold-verso");
          if (old) { old.remove(); return 0; }
          const d = document.createElement("div");
          d.id = "gatefold-verso";
          d.setAttribute("aria-hidden", "true");
          d.style.cssText = "height:1px;margin:0;padding:0;break-after:column;-webkit-column-break-after:always;";
          document.body.insertBefore(d, document.body.firstChild);
          return 1;
        },
        removeVerso: function () {
          let removed = 0;
          const old = document.getElementById("gatefold-verso");
          if (old) { old.remove(); removed = 1; }
          const pin = document.getElementById("gatefold-pin");
          if (pin) { const parent = pin.parentNode; pin.remove(); if (parent) { parent.normalize(); } removed = 1; }
          return removed;
        },
        // One page's twin of `pinToTop`: starts the page at `quote` unless it already does, but for the end of a word
        // begun on the page before. A new look (a font, the text's size, its spacing, the margins) cuts the chapter into
        // new pages, and the page that holds his words began dozens of words before them, or a few on their own line
        // (FineTunePlaceUITests). A break from an earlier look goes first: this layout's lines decide where the page
        // starts. When his first word is the end of one begun on the page before, the break goes before that whole word,
        // never inside it, so the page still holds his opening words (`VisibleRange.contains`).
        // Returns 1 when a break went in.
        pinPage: function (quote) {
          if (window.parent !== window) { return 0; } // a fixed-layout page is painted in its place
          const laidOut = parseInt(getComputedStyle(document.documentElement).columnCount, 10);
          if (!isNaN(laidOut) && laidOut !== 1) { return 0; }
          // Taking an earlier break out moves the page under the reader, so the new one then always goes in.
          const old = document.getElementById("gatefold-pin");
          if (old) { const parent = old.parentNode; old.remove(); if (parent) { parent.normalize(); } }
          const words = norm(quote).split(" ").slice(0, 8).map(function (w) { return w.replace(/[.*+?^{}$()|[\]\\]/g, "\\$&"); });
          if (!words.length || !words[0]) { return null; }
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = []; let text = "";
          while (walker.nextNode()) { nodes.push([walker.currentNode, text.length]); text += walker.currentNode.data; }
          const m = new RegExp(words.join("\\s+")).exec(text);
          if (!m) { return null; }
          let at = m.index;
          const letter = /[\p{L}\p{N}]/u;
          if (letter.test(text[at])) { while (at > 0 && letter.test(text[at - 1])) { at -= 1; } }
          for (const [node, start] of nodes) {
            if (start + node.data.length <= at) { continue; }
            const offset = at - start;
            const range = document.createRange();
            range.setStart(node, offset);
            range.setEnd(node, Math.min(node.data.length, offset + 1));
            if (!old) {
              const rect = range.getBoundingClientRect();
              const w = window.innerWidth;
              if (rect.left < 0 || rect.left >= w) { return 0; }
              const head = first(0, w);
              if (!head) { return 0; }
              const before = document.createRange();
              before.setStart(head.startContainer, head.startOffset);
              before.setEnd(node, offset);
              if (norm(before.toString()).split(" ").length <= 1) { return 0; }
            }
            const rest = offset > 0 ? node.splitText(offset) : node;
            const pin = document.createElement("span");
            pin.id = "gatefold-pin";
            pin.setAttribute("aria-hidden", "true");
            pin.style.cssText = "display:block;height:0;margin:0;padding:0;break-before:column;-webkit-column-break-before:always;";
            rest.parentNode.insertBefore(pin, rest);
            return 1;
          }
          return null;
        },
        // Starts a new column at `quote`, so on an unfold the reader's words open the left page instead
        // of sitting halfway down it. Only when they would be more than two lines down. Returns 1 when
        // a break went in.
        pinToTop: function (quote) {
          if (window.parent !== window) { return 0; } // a fixed-layout page is painted in its place
          if (document.getElementById("gatefold-pin")) { return 0; }
          // Judged only on a page laid out in two columns: a break placed from one wide column's lines lands
          // wherever those put it, and once two columns arrive the spread can open past his page's first words
          // (gatefold#482, the columns reaching Readium after the restore).
          const laidOut = parseInt(getComputedStyle(document.documentElement).columnCount, 10);
          if (!isNaN(laidOut) && laidOut !== 2) { return 0; }
          const words = norm(quote).split(" ").slice(0, 8).map(function (w) { return w.replace(/[.*+?^{}$()|[\]\\]/g, "\\$&"); });
          if (!words.length || !words[0]) { return null; }
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = []; let text = "";
          while (walker.nextNode()) { nodes.push([walker.currentNode, text.length]); text += walker.currentNode.data; }
          const m = new RegExp(words.join("\\s+")).exec(text);
          if (!m) { return null; }
          for (const [node, start] of nodes) {
            if (start + node.data.length <= m.index) { continue; }
            const offset = m.index - start;
            const range = document.createRange();
            range.setStart(node, offset);
            range.setEnd(node, Math.min(node.data.length, offset + 1));
            const rect = range.getBoundingClientRect();
            const w = window.innerWidth;
            if (rect.left < 0 || rect.left >= w) { return 0; }
            // The column's own first line, whatever the page's top margin (the folded Duo clears its camera).
            const x0 = rect.left >= w / 2 ? w / 2 : 0;
            const head = first(x0, x0 + w / 2);
            if (!head) { return 0; }
            const top = head.getBoundingClientRect().top;
            const line = parseFloat(getComputedStyle(node.parentElement || document.body).lineHeight) || 24;
            if (rect.top - top <= line * 2.2) { return 0; }
            const rest = offset > 0 ? node.splitText(offset) : node;
            const pin = document.createElement("span");
            pin.id = "gatefold-pin";
            pin.setAttribute("aria-hidden", "true");
            pin.style.cssText = "display:block;height:0;margin:0;padding:0;break-before:column;-webkit-column-break-before:always;";
            rest.parentNode.insertBefore(pin, rest);
            return 1;
          }
          return null;
        },
        // How many pages the script reads the screen as.
        pages: function () { return twoPages() ? 2 : 1; },
        // UI tests (gatefold#303): how many columns of text are on screen, from the laid-out lines themselves.
        // A line that crosses the middle is one column; lines on both sides with none across are two.
        columns: function () {
          const w = window.innerWidth, h = window.innerHeight, mid = w / 2;
          let left = 0, right = 0, across = 0;
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const range = document.createRange();
          while (walker.nextNode()) {
            const node = walker.currentNode;
            if (!norm(node.data)) { continue; }
            range.selectNodeContents(node);
            for (const r of range.getClientRects()) {
              if (r.width < 1 || r.right <= 0 || r.left >= w || r.bottom <= 0 || r.top >= h) { continue; }
              if (r.left < mid - 8 && r.right > mid + 8) { across += 1; } else if (r.left >= mid - 8) { right += 1; } else { left += 1; }
            }
          }
          const css = parseInt(getComputedStyle(document.documentElement).columnCount, 10);
          const shown = across > 0 ? 1 : (left > 0 && right > 0 ? 2 : (left + right > 0 ? 1 : 0));
          return "columns " + shown + " css " + (isNaN(css) ? "auto" : css) + " lines " + across + "/" + left + "/" + right + " view " + Math.round(w);
        },
        // All the text on screen, whitespace collapsed. A spread is read page by page: from the left
        // page's first words to the right page's last. Scanned across both pages at once, a left page
        // opening with a picture (whose caption is never a place) started at the right page's first
        // line, and his words on the left page read as off screen (Real unfold, #58).
        visibleText: function () {
          const w = window.innerWidth;
          const two = twoPages();
          const left = first(0, two ? w / 2 : w);
          const a = left || (two ? first(w / 2, w) : null);
          const b = two ? (last(w / 2, w) || last(0, w / 2)) : last(0, w);
          if (!a || !b) { return null; }
          // Read from the left page to the right, a right-to-left spread gives one and the same character for both. That is a
          // page not read: the letters from there back to the start of its word passed for all its text, and his words for gone.
          if (a.compareBoundaryPoints(Range.START_TO_START, b) >= 0) { return null; }
          const range = document.createRange();
          try {
            // From the start of that word, as his words are taken (`anchor`): scrolled to part of a line, the page's first
            // character can be inside a word, and his own first words read as off the page they were taken from.
            range.setStart(a.startContainer, Math.min(a.startOffset, firstWordAt(a.startContainer, a.startOffset, left ? 0 : w / 2)));
            range.setEnd(b.startContainer, b.startOffset);
          } catch (e) { return null; }
          const text = norm(range.toString());
          return text ? text : null;
        },
        // UI tests: a picture is drawn on screen (a book's cover has one and no words). Asked of WebKit's hit test at
        // the points of a grid over the window: a picture taller than its column is painted on into the next page, and
        // its box's rects still name the column it began in, so on the page after a cover its bottom slice read as off
        // screen (Moby-Dick on the Duo, probe run 46618500140). An <img> counts once it has decoded (complete, with a
        // width); an SVG once the document has loaded, which waits for its <image>s. The window spans both pages of a
        // spread, so a picture on either page counts.
        visiblePicture: function () {
          const w = window.innerWidth, h = window.innerHeight, n = 9;
          const loaded = document.readyState === "complete";
          for (let i = 0; i < n; i++) {
            for (let j = 0; j < n; j++) {
              const at = document.elementFromPoint((j + 0.5) * w / n, (i + 0.5) * h / n);
              const pic = at && at.closest ? at.closest("img, svg") : null;
              if (!pic || getComputedStyle(pic).visibility === "hidden") { continue; }
              if (pic.tagName.toLowerCase() === "img" ? pic.complete && pic.naturalWidth > 0
                  : loaded && pic.querySelector("image, path, rect, circle, ellipse, polygon, polyline, line, use")) { return true; }
            }
          }
          return false;
        },
      };
      // WebKit's first layout of a chapter in columns can leave a table row a line too tall (the title page's
      // "London / George Allen." row, 95 points for 62, on 19 of 20 searches on CI's folded Duo, probe run
      // 46263127158). The next change to the body lays the chapter out again and the row shrinks: Readium's first
      // mark did it after the page was placed, and every word after the row moved back, the match a page back
      // (gatefold#653's slip). Any element added to the body, in or out of flow, does it, and it holds once the
      // element is gone, so before the page is read the chapter is laid out again once, with an empty element added
      // and taken away. Once for each document, settings and size: Readium's settings and a new size each lay it
      // out from the start.
      let laidOut = null;
      function settleLayout() {
        if (document.readyState !== "complete" || !document.body) { return; }
        const key = location.pathname + "|" + document.documentElement.style.cssText + "|" + window.innerWidth + "x" + window.innerHeight;
        if (laidOut === key) { return; }
        laidOut = key;
        const nudge = document.createElement("div");
        nudge.style.cssText = "position: absolute; width: 0; height: 0; pointer-events: none;";
        document.body.appendChild(nudge);
        void document.body.offsetHeight;
        nudge.remove();
        void document.body.offsetHeight;
      }
      Object.keys(window.gatefold).forEach(function (name) {
        const read = window.gatefold[name];
        window.gatefold[name] = function () { settleLayout(); return read.apply(window.gatefold, arguments); };
      });
      return true;
    })();
    """#

    static func anchor(column: Int, contentsAnchors: [String] = []) -> String {
        let ids = (try? JSONEncoder().encode(contentsAnchors)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "JSON.stringify(window.gatefold ? window.gatefold.anchor(\(column == 1 ? "0.5" : "0"), \(ids)) : null)"
    }

    /// The first words on screen (`anchor`) and, from the same run of the page's script, where the page stands
    /// (`geometry`): the words, their place and their spread from one read (`{ a, g }`).
    static func anchorWithGeometry(column: Int, contentsAnchors: [String] = []) -> String {
        let ids = (try? JSONEncoder().encode(contentsAnchors)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "JSON.stringify(window.gatefold ? { a: window.gatefold.anchor(\(column == 1 ? "0.5" : "0"), \(ids)), g: JSON.parse(window.gatefold.geometry()) } : null)"
    }

    /// The first words of the screen a turn reaches, read before it moves (`dx` 1 forward, -1 back).
    static func screenWords(_ dx: Int, contentsAnchors: [String] = []) -> String {
        let ids = (try? JSONEncoder().encode(contentsAnchors)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "window.gatefold ? window.gatefold.screenWords(\(dx), \(ids)) : null"
    }

    /// True once the page's own script sees itself scrolled to `x` (within half a point), false if it doesn't within
    /// `ms`: watched on the page's scroll events, nothing polls. A function body for `callAsyncJavaScript`. WebKit's
    /// scroll view can come back before the page hears of it: on main's iPad (run 46805826419) a laid-back page's scroll
    /// view was back at 900 pt and the page, asked then, still answered 1800, the page beneath.
    static let scrollComesBack = """
    const near = () => Math.abs(window.scrollX - x) <= 0.5;
    if (near()) return true;
    return await new Promise((done) => {
      let timer = null;
      const end = (back) => { removeEventListener('scroll', look); clearTimeout(timer); done(back); };
      const look = () => { if (near()) end(true); };
      timer = setTimeout(() => end(near()), ms);
      addEventListener('scroll', look, { passive: true });
    });
    """

    /// True once the page's own script sees itself scrolled to `to` on `axis` ("x" across, "y" down; within half a
    /// point), false if it doesn't within `ms`: watched on the page's scroll events, nothing polls. A function body for
    /// `callAsyncJavaScript`. After a native scroll, WebKit tells the page later (`scrollComesBack` is this, across).
    static let scrollReaches = """
    const at = () => axis === 'y' ? window.scrollY : window.scrollX;
    const near = () => Math.abs(at() - to) <= 0.5;
    if (near()) return true;
    return await new Promise((done) => {
      let timer = null;
      const end = (ok) => { removeEventListener('scroll', look); clearTimeout(timer); done(ok); };
      const look = () => { if (near()) end(true); };
      timer = setTimeout(() => end(near()), ms);
      addEventListener('scroll', look, { passive: true });
    });
    """

    /// Answers once the page's layout has what it is laid out from: the document's load (`readyState` "complete", or
    /// its `load` event), every stylesheet `<link>` loaded or failed, and its fonts ready. Or at `ms`, whichever is
    /// first; a wait the load ended, one task after it. Heard on those events alone, never on frames: a hidden page may
    /// get no `requestAnimationFrame` (ourostack/swift-toolkit#42), and a wait for frames would always run to its limit
    /// there. A page measured before
    /// its stylesheets came was laid out again once they did, and his anchor moved two pages on after the last resort's
    /// check had found it on screen (run 47676665399). A function body for `callAsyncJavaScript`. Answers
    /// `{ended, ms, waiting}` (`settleAnswer`): `ended` is "settled" or "limit", `waiting` what was still owed then.
    static let layoutSettled = """
    const began = performance.now();
    const owed = new Set();
    const waits = [];
    const owe = (name, promise) => {
      owed.add(name);
      waits.push(promise.then(() => owed.delete(name), () => owed.delete(name)));
    };
    // A wait the load ended ends a task after it, so work the page's own load handlers set going in a task is in by
    // then: this listener runs after theirs (gatefold#1097).
    if (document.readyState !== 'complete') {
      owe('load', new Promise((done) => addEventListener('load', () => setTimeout(done, 0), { once: true })));
    }
    // A link whose sheet is null hasn't loaded, or failed. Once the document's load has come, a parser's link has
    // done one or the other, so only a link before then is waited on: a failed one never fires again.
    if (document.readyState !== 'complete') {
      Array.from(document.querySelectorAll('link[rel~="stylesheet"]')).forEach((link, i) => {
        if (link.sheet || link.disabled) return;
        owe('stylesheet ' + (link.getAttribute('href') || i), new Promise((done) => {
          link.addEventListener('load', done, { once: true });
          link.addEventListener('error', done, { once: true });
        }));
      });
    }
    if (document.fonts && document.fonts.status !== 'loaded') owe('fonts', document.fonts.ready);
    const all = Promise.all(waits).then(() => 'settled');
    const limit = new Promise((done) => setTimeout(() => done('limit'), ms));
    const ended = await Promise.race([all, limit]);
    return { ended: ended, ms: Math.round(performance.now() - began), waiting: Array.from(owed) };
    """

    /// `layoutSettled`'s answer: "settled" or "limit", how long it waited, and what it was still owed at the limit.
    struct LayoutSettle: Equatable {
        var ended: String
        var ms: Int
        var waiting: [String]
        var settled: Bool { ended == "settled" }
    }

    /// `layoutSettled`'s answer, as `callAsyncJavaScript` hands it back; nil for anything else.
    static func settleAnswer(_ reply: Any?) -> LayoutSettle? {
        guard let dict = reply as? [String: Any], let ended = dict["ended"] as? String,
              let ms = (dict["ms"] as? NSNumber)?.intValue else { return nil }
        return LayoutSettle(ended: ended, ms: ms, waiting: dict["waiting"] as? [String] ?? [])
    }

    /// The scripts the reader adds to each of its pages, run at the page's start (`ReaderHostController`'s
    /// `setupUserScripts`).
    static let pageStartScripts: [String] = [picturesPaintWhole]

    /// Every picture on the page is painted from a decode made as it paints (`decoding = 'sync'`), set as the parser
    /// adds it, before its first paint. Left to itself, WebKit paints a big picture drawn small (a book's cover) from a
    /// decode of its own, made later off the page's thread, and paints nothing there until it is done: the page said it
    /// was ready with the cover still missing, and the opening cover lifted onto a bare cover page (gatefold#1092). Set
    /// later, on a picture already painted, it changes nothing until something paints it again. An SVG's pictures too.
    static let picturesPaintWhole = """
    (() => {
      const whole = (el) => {
        if ((el.localName === 'img' || el.localName === 'image') && 'decoding' in el) el.decoding = 'sync';
        if (el.querySelectorAll) el.querySelectorAll('img, image').forEach((i) => { if ('decoding' in i) i.decoding = 'sync'; });
      };
      new MutationObserver((records) => {
        for (const r of records) r.addedNodes.forEach((n) => { if (n.nodeType === 1) whole(n); });
      }).observe(document, { childList: true, subtree: true });
    })();
    """

    /// Answers once the page is ready to be shown (`PageReady`, gatefold#850): its fonts are ready, the images in view
    /// (an SVG's pictures too) are decoded, and two frames have passed with no resize of the scrolling element or the body, counted once the
    /// observer's first report is in. Resizes are heard from a ResizeObserver, nothing reads sizes each frame; at 20
    /// frames, or after 2.5 s, it answers anyway, unsettled. A function body for `callAsyncJavaScript`: the host's
    /// await is the signal, and a document replaced while it waits fails the call. Answers `{href, frames, settled}`
    /// (`readyAnswer`).
    static let pageReady = """
    let frames = 0, quiet = 0, over = false, watch = null;
    const work = (async () => {
      if (document.fonts) await document.fonts.ready;
      const vw = window.innerWidth, vh = window.innerHeight;
      const shown = (i) => {
        const r = i.getBoundingClientRect();
        return r.right > 0 && r.left < vw && r.bottom > 0 && r.top < vh;
      };
      const inView = Array.from(document.images).filter(shown);
      // An SVG picture (a Gutenberg cover's) isn't in document.images: its source is decoded through an Image of it.
      const svgs = Array.from(document.querySelectorAll('svg image')).filter(shown).map((i) => {
        const href = i.getAttribute('href') || i.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
        if (!href) return null;
        const im = new Image();
        im.src = new URL(href, i.baseURI || document.baseURI).href;
        return im;
      }).filter((i) => i);
      await Promise.all(inView.concat(svgs).map((i) => i.decode().catch(() => {})));
      if (over) return false;
      const root = document.scrollingElement || document.documentElement;
      let resized = false, first = 0;
      const seen = new WeakSet();
      // A resize observer reports each target once as it starts: that first report is no resize.
      watch = new ResizeObserver((entries) => {
        for (const e of entries) {
          if (seen.has(e.target)) resized = true; else { seen.add(e.target); first += 1; }
        }
      });
      const targets = [root];
      if (document.body && document.body !== root) targets.push(document.body);
      targets.forEach((t) => watch.observe(t));
      const frame = () => new Promise((done) => requestAnimationFrame(done));
      // Each frame, whether the page resized since the last: the observer reports after a frame's layout, so a
      // resize in one frame is heard in the next. Quiet frames count only once every first report is in: a resize
      // in the frame of the first report is folded into it, unheard.
      while (quiet < 2 && frames < 20 && !over) {
        await frame();
        frames += 1;
        if (first < targets.length) { resized = false; continue; }
        quiet = resized ? 0 : quiet + 1;
        resized = false;
      }
      return !over;
    })();
    // A page that gets no frames (off screen, as a closed reader's is) answers by its own deadline, unsettled, so no
    // call is left waiting on it. Past the host's own (2 s), so the host has already fallen back by then.
    const late = new Promise((done) => setTimeout(() => done(false), 2500));
    const finished = await Promise.race([work, late]);
    over = true;
    if (watch) watch.disconnect();
    return { href: location.href, frames: frames, settled: finished && quiet >= 2 };
    """

    /// `pageReady`'s answer, as `callAsyncJavaScript` hands it back; nil for anything else.
    static func readyAnswer(_ reply: Any?) -> PageReady.Answer? {
        guard let dict = reply as? [String: Any], let href = dict["href"] as? String,
              let frames = (dict["frames"] as? NSNumber)?.intValue, let settled = dict["settled"] as? Bool else { return nil }
        return PageReady.Answer(href: href, frames: frames, settled: settled)
    }

    /// What a tap on the page must reach (`TurnZoneTaps`): each box on screen of a link or anything Readium counts as
    /// interactive (its `findNearestInteractiveElement`), and of each highlight (Readium's decoration groups), as
    /// [left, top, right, bottom, inBook] in the web view's own coordinates, where inBook is 1 for a link to a place in
    /// the book. A function body for `callAsyncJavaScript`. It reads after the page's next two frames, as Readium draws
    /// a highlight's change in a frame of its own, and gives null for a page in a frame (a fixed-layout page is an
    /// iframe in Readium's wrapper page, and its links are out of this script's reach). With `watch`, it first leaves
    /// observers behind, once a page, that tell `PageMoveWatch` when the page's content moves.
    static let hitMap = """
    await Promise.race([new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))),
                        new Promise((done) => setTimeout(done, 100))]);
    if (document.querySelector('iframe, frame, object, embed')) return null;
    if (watch && !window.__gatefoldMoveWatch && window.webkit && webkit.messageHandlers && webkit.messageHandlers.gatefoldMoved) {
      window.__gatefoldMoveWatch = true;
      let queued = false;
      const moved = () => { if (queued) return; queued = true;
        requestAnimationFrame(() => { queued = false;
          // Gone while the handler goes back on at a read, or on a page Readium keeps for reuse: nothing to tell.
          const h = webkit.messageHandlers.gatefoldMoved; if (h) h.postMessage(0); }); };
      // A resize observer reports each target once as it starts: that first report is no move.
      const sized = new WeakSet();
      const resized = new ResizeObserver((entries) => { let fresh = false;
        for (const e of entries) { if (sized.has(e.target)) fresh = true; else sized.add(e.target); }
        if (fresh) moved(); });
      resized.observe(document.documentElement); if (document.body) resized.observe(document.body);
      new MutationObserver(moved).observe(document.documentElement, { subtree: true, childList: true, attributes: true, characterData: true });
      // An image moves the page once it is decoded, not at its load: WebKit paints it after decoding, and a leaf
      // pictured between the two lacked it (run 47521415237). decode() resolves once it can paint; moved's frame is
      // the one that paints it. One that fails to decode is told at once.
      document.addEventListener('load', (e) => { const t = e.target;
        if (t instanceof HTMLImageElement && t.decode) t.decode().then(() => requestAnimationFrame(moved), moved); else moved(); }, true);
      if (document.fonts) document.fonts.addEventListener('loadingdone', moved);
    }
    const vw = window.innerWidth, vh = window.innerHeight, out = [];
    const take = (el) => { const a = el.closest('a[href]'), h = a ? a.getAttribute('href') : '';
      const inBook = a && !/^[a-z][a-z0-9+.-]*:/i.test(h) ? 1 : 0;
      for (const r of el.getClientRects()) {
        if (r.width > 0 && r.height > 0 && r.right > 0 && r.left < vw && r.bottom > 0 && r.top < vh) out.push([r.left, r.top, r.right, r.bottom, inBook]);
      } };
    document.querySelectorAll('a, a *, audio, button, canvas, details, input, label, option, select, textarea, video, [contenteditable]:not([contenteditable="false"])').forEach(take);
    document.querySelectorAll('[data-group] > div > *').forEach(take);
    return JSON.stringify(out);
    """

    static let visibleText = "window.gatefold ? window.gatefold.visibleText() : null"

    /// UI tests (`-GatefoldLateImage`): a 200-point image with no picture yet, placed in the text at the page's middle, as
    /// a book's image whose box is laid out before its picture loads. Answers "placed" or "none".
    static let lateImagePlace = """
    (() => { const r = document.caretRangeFromPoint ? document.caretRangeFromPoint(innerWidth / 2, innerHeight / 2) : null;
      if (!r) return 'none';
      const img = document.createElement('img'); img.id = 'gatefoldLateImage'; img.alt = '';
      // Its box is fixed whatever the book's styles say (Readium's make a picture's height its own), so its picture
      // arriving repaints the page and moves nothing.
      img.style.cssText = 'width:200px !important;height:200px !important;max-width:none !important;' +
        'max-height:none !important;display:inline-block !important;vertical-align:top !important;margin:0 !important';
      r.insertNode(img); return 'placed'; })()
    """

    /// UI tests: where the late image is in the page's view, and whether its picture has arrived:
    /// "x y w h of W H complete natural".
    static let lateImageWhere = """
    (() => { const img = document.getElementById('gatefoldLateImage'); if (!img) return 'none';
      const r = img.getBoundingClientRect();
      return [r.left, r.top, r.width, r.height].map(Math.round).join(' ') + ' of ' + innerWidth + ' ' + innerHeight +
        ' ' + img.complete + ' ' + img.naturalWidth; })()
    """

    /// UI tests: the late image's picture arrives, a red square that fills its box. Answers "arrived" or "none".
    static let lateImageArrive = """
    (() => { const img = document.getElementById('gatefoldLateImage'); if (!img) return 'none';
      img.src = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGO4IyICAALUAQVZcNPCAAAAAElFTkSuQmCC';
      return 'arrived'; })()
    """
    /// 1 when the loaded page's document has no words at all, only pictures (a book's cover): waiting for its words is
    /// waiting for nothing. Judged by the document, never by what has rendered: a chapter whose words lay out late, or
    /// are hidden for now, has text nodes, so it is never wordless. A script's or a style's text isn't words; a page with
    /// no picture either (nothing loaded yet) isn't wordless.
    static let wordless = """
        (function(){var b=document.body;if(document.readyState!=='complete'||!b){return 0;}
        var w=document.createTreeWalker(b,NodeFilter.SHOW_TEXT);
        for(var n=w.nextNode();n;n=w.nextNode()){var p=n.parentNode?n.parentNode.nodeName.toLowerCase():'';
        if(p==='script'||p==='style'||p==='noscript'||p==='template'){continue;}if(/\\S/.test(n.nodeValue)){return 0;}}
        return b.querySelector('img,svg,image,picture,canvas,video,object')?1:0;})()
        """
    static let columns = "window.gatefold ? window.gatefold.columns() : null"
    static let visiblePicture = "window.gatefold ? window.gatefold.visiblePicture() : null"

    static func progressionOf(_ quote: String) -> String {
        let q = (try? JSONEncoder().encode(quote)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "window.gatefold ? window.gatefold.progressionOf(\(q)) : null"
    }

    static func progressionsOf(_ quote: String) -> String {
        let q = (try? JSONEncoder().encode(quote)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "window.gatefold ? window.gatefold.progressionsOf(\(q)) : null"
    }

    static func progressionOfId(_ id: String) -> String {
        let q = (try? JSONEncoder().encode(id)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "window.gatefold ? window.gatefold.progressionOfId(\(q)) : null"
    }

    /// The body of an async function that takes `id`.
    static let placeAtBreak = "return window.gatefold ? window.gatefold.placeAtBreak(id) : null"

    static func placePicked(_ picked: PickedWhat, near: Double) -> String {
        struct Spec: Encodable { var id: String?; var highlight: String?; var before: String?; var after: String?; var near: Double }
        let spec = switch picked {
        case let .element(id): Spec(id: id, near: near)
        case let .words(text): Spec(highlight: text.highlight ?? "", before: String((text.before ?? "").suffix(20)),
                                    after: String((text.after ?? "").prefix(20)), near: near)
        }
        let json = (try? JSONEncoder().encode(spec)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "window.gatefold ? window.gatefold.placePicked(\(json)) : null"
    }

    static let pageEnd = "window.gatefold ? window.gatefold.pageEnd() : null"
    /// How far before the page's edge `pageRange` starts, in points.
    static let pageRangeLead = 2.0
    static let pageRange = "window.gatefold ? window.gatefold.pageRange() : null"
    static let geometry = "window.gatefold ? window.gatefold.geometry() : null"
    /// `geometry`, with where each of the chapter's contents anchors starts.
    static func geometry(startsOf anchors: [String], fileIsListed: Bool) -> String {
        guard !anchors.isEmpty else { return geometry }
        let ids = (try? JSONEncoder().encode(anchors)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "window.gatefold ? window.gatefold.geometry(\(ids), \(fileIsListed)) : null"
    }
    /// The page a page between two is partly on, `{s, e, doc}`; null when it stands on one.
    static let pageItBeganIn = "window.gatefold ? window.gatefold.pageItBeganIn() : null"
    /// 1 when the page was between two pages and is now on the one it began in.
    static let standOnAPage = "window.gatefold ? window.gatefold.standOnAPage() : null"

    /// Readium's script reports where the page is on each scroll (`progressionChanged`); a scroll event with no scroll
    /// makes it report the page as it stands.
    static let reportScroll = "window.dispatchEvent(new Event('scroll')); true"

    /// UI tests only (`LaunchOptions.loseMoveReport`): Readium's script tells Readium where the page is after each scroll
    /// (`progressionChanged`, a first and a last progression). Every report of a place past the page's start is dropped,
    /// or with `stale` reports that progression instead, until the page is asked to report again (`moveReportHeard`).
    /// Not only the first: Readium drops a report made before its spread has loaded and keeps only the last of reports
    /// 0.3 s apart, so a later real report could put Readium right before the cover lifted (App run 46751781391).
    /// `held`: no report past the start reaches Readium, not even the stale one, until `staleReportLetGo`, so the
    /// stale-report wait always runs (`LaunchOptions.forceRevealDuringStaleWait`).
    static func loseMoveReport(stale: Double?, held: Bool = false) -> String {
        let instead = stale.map { "{ first: \($0), last: \($0) + (body.last - body.first) }" } ?? "null"
        return """
        (function () {
          var handlers = window.webkit && window.webkit.messageHandlers;
          var handler = handlers && handlers.progressionChanged;
          if (!handler || window.gatefoldLosesMoveReport) { return; }
          window.gatefoldLosesMoveReport = true;
          window.gatefoldStaleReportHeld = \(held);
          var proto = Object.getPrototypeOf(handler), post = proto.postMessage;
          proto.postMessage = function (body) {
            if (!window.gatefoldMoveReportHeard && body && typeof body.first === "number" && typeof body.last === "number" && body.first > 0.01) {
              if (window.gatefoldStaleReportHeld) { return; }
              var instead = \(instead);
              if (instead) { return post.call(this, instead); }
              return;
            }
            return post.apply(this, arguments);
          };
        })();
        """
    }
    /// UI tests only (`-GatefoldLoseMoveReport <progression>`): whether the restore's first cover in this launch still
    /// waits for Readium to name the stale place the hook reports. The hook swaps the page's own report, and Readium drops
    /// reports made before its spread loaded and keeps only the last of reports 0.3 s apart, so on a starved runner the
    /// swapped report reached Readium 236 ms after the cover lifted, and the test had no stale place to catch (App run
    /// 46868503190, ipad-place-rest). Never with the report lost ("YES"), and never past the first lift.
    static func staleReportStillOnItsWay(stale: Double?, named: Double?, firstLift: Bool) -> Bool {
        guard let stale, firstLift else { return false }
        guard let named else { return true }
        return abs(named - stale) >= 0.01
    }
    /// UI tests only: the page's reports reach Readium as they are again (`loseMoveReport`), sent as the page is asked to
    /// report again.
    static let moveReportHeard = "window.gatefoldMoveReportHeard = true; true"
    /// UI tests only: the stale report held back (`loseMoveReport`'s `held`) may reach Readium now.
    static let staleReportLetGo = "window.gatefoldStaleReportHeld = false; true"
    /// UI tests only (`-GatefoldLoseMoveReport <progression>`): sends Readium the stale place at once, while the restore's
    /// first cover waits for it (`ReaderHostController.letTheStaleReportReachReadium`). Not through a scroll event: Readium's
    /// script reports a scroll only from its next frame, and on main run 47925560180 the page drew none through the wait's
    /// 3 s. Posted through the hook, which passes it on as the stale place.
    static func askForTheStaleReport(stale: Double) -> String {
        """
        (function () {
          var root = document.scrollingElement, width = root && root.scrollWidth;
          var span = width ? window.innerWidth / width : 0;
          window.webkit.messageHandlers.progressionChanged.postMessage({ first: \(stale), last: Math.min(1, \(stale) + span) });
          return true;
        })()
        """
    }

    /// UI tests only (`LaunchOptions.loseTurnReport`): once `loseReportsFromNow` has run, Readium's script tells Readium
    /// nothing more of where the page is (`progressionChanged`), so Readium keeps naming the page it last heard of.
    static let loseReportsWhenAsked = """
    (function () {
      var handlers = window.webkit && window.webkit.messageHandlers;
      var handler = handlers && handlers.progressionChanged;
      if (!handler || window.gatefoldLosesReports !== undefined) { return; }
      window.gatefoldLosesReports = false;
      var proto = Object.getPrototypeOf(handler), post = proto.postMessage;
      proto.postMessage = function (body) {
        if (window.gatefoldLosesReports && body && typeof body.first === "number") { return; }
        return post.apply(this, arguments);
      };
    })();
    """
    static let loseReportsFromNow = "window.gatefoldLosesReports = true; true"

    static func sideOf(_ quote: String) -> String {
        let q = (try? JSONEncoder().encode(quote)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "window.gatefold ? window.gatefold.sideOf(\(q)) : null"
    }

    static let toggleVerso = "window.gatefold ? window.gatefold.toggleVerso() : null"

    static func pinToTop(_ quote: String) -> String {
        let q = (try? JSONEncoder().encode(quote)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "window.gatefold ? window.gatefold.pinToTop(\(q)) : null"
    }
    static func pinPage(_ quote: String) -> String {
        let q = (try? JSONEncoder().encode(quote)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "window.gatefold ? window.gatefold.pinPage(\(q)) : null"
    }
    static let removeVerso = "window.gatefold ? window.gatefold.removeVerso() : null"
    /// 1 on a page our script hasn't been installed on yet: one loaded since the last look.
    static let isFresh = "window.gatefold ? 0 : 1"
    /// The page's columns, for `ColumnsLanded`: the count its style asks for (Readium's, 0 when the style leaves it to
    /// the width); of the first 20 paragraphs over 200 characters as laid out, the widest column's width of one and
    /// whether any starts in the right half of a page (1 or 0); and the page's width. A paragraph's client rects are
    /// its pieces, one per column it runs through, each that column's width.
    static let columnsLaidOut = """
        (function(){var n=parseInt(getComputedStyle(document.documentElement).columnCount,10),W=window.innerWidth,
        wide=0,right=0,k=0,ps=document.querySelectorAll('p');
        for(var i=0;i<ps.length&&k<20;i++){if((ps[i].textContent||'').length<=200)continue;k++;
        var rs=ps[i].getClientRects();for(var j=0;j<rs.length;j++){var r=rs[j];if(r.width>wide)wide=r.width;
        if(W>0&&((r.left%W)+W)%W>=W/2)right=1;}}
        return [isNaN(n)?0:n,wide,right,W];})()
        """

    static func setColumns(_ n: Int) -> String { "window.gatefoldColumns = \(n); true" }

    /// "CHAPTER XIX." reads as "Chapter XIX": shouting headings are softened, numerals kept.
    static func tidyHeading(_ s: String) -> String { Headings.tidy(s) }

    static func normalize(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// What a jump of his went to: an element of the file, or words in it (a search result's, a highlight's).
enum PickedWhat: Equatable, Sendable {
    case element(String)
    case words(Locator.Text)
}

/// Where that is in the page as laid out now, below 0 when the file doesn't show it, and the first words there, when
/// they can be found again by themselves.
struct PickedFound: Decodable, Equatable, Sendable {
    var p: Double
    var words: String?
}

/// Whether a page is laid out in the reader's columns: one definition for the restore's wait for the page to take its
/// size and for its wait for columns that land late.
enum ColumnsLanded {
    /// `answer` is `ReaderJS.columnsLaidOut`'s, `width` the width the page should be laid out in, in points; nil when
    /// the page gave no answer.
    ///
    /// A style changes at once; the page is laid out in it later, and until then the old columns stand (ReopenAfterControls
    /// round 5: the style read 2 while a paragraph ran 1100 pt wide on a 1376 pt spread). So the style's count must be
    /// the reader's (or left to the width), the page laid out at that width, and its paragraphs in those columns: in
    /// two, none wider than half the page; in one, none starting in a page's right half. One column is never judged
    /// by how wide its lines are: Readium caps a line's length, and a capped line in one column can be under half the
    /// page. A page with no long paragraph is judged by its style alone.
    static func landed(_ answer: Any?, wanted: Int, width: Double) -> Bool? {
        guard let page = read(answer) else { return nil }
        guard page.css == 0 || page.css == wanted else { return false }
        guard width <= 0 || abs(page.width - width) < 1 else { return false }
        guard page.widest > 0, page.width > 0 else { return true }
        switch wanted {
        case 2: return page.widest <= page.width / 2 + 1
        case 1: return !page.inRightHalf
        default: return true
        }
    }

    /// For the log, with no book text.
    static func describe(_ answer: Any?) -> String {
        guard let page = read(answer) else { return "no answer" }
        return "style \(page.css) columns, paragraphs up to \(Int(page.widest.rounded())) pt wide"
            + (page.inRightHalf ? ", one in a page's right half" : "") + ", on a page \(Int(page.width.rounded())) pt wide"
    }

    private static func read(_ answer: Any?) -> (css: Int, widest: Double, inRightHalf: Bool, width: Double)? {
        guard let a = answer as? [Any], a.count == 4, let css = (a[0] as? NSNumber)?.intValue,
              let widest = (a[1] as? NSNumber)?.doubleValue, let right = (a[2] as? NSNumber)?.intValue,
              let width = (a[3] as? NSNumber)?.doubleValue else { return nil }
        return (css, widest, right != 0, width)
    }
}
