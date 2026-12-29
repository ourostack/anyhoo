"""Makes the trial's two made-up books: left to right (with chapters that have no anchor, chapters partway into a file, and a link) and right to left."""
import sys, zipfile
out = sys.argv[1]
WORDS = ["one","two","three","four","five","six","seven","eight","nine","ten"]
EN = "the lamp on the long table burned low while the rain went on over the roofs and nobody spoke of the letter".split()
HE = "אור שמש ים הר עץ בית ספר דרך עיר לילה יום רוח מים אבן שדה גשם חלון דלת כוכב ירח".split()
OWN = False
def para(ch, p, rtl):
    if OWN: return " ".join(f"{(HE if rtl else EN)[(p + k) % 20]}{ch * 100000 + p * 100 + k}" for k in range(45)) + "."
    src = HE if rtl else EN
    body = " ".join(f"{src[(p * 7 + ch * 3 + k) % len(src)]}{ch * 100000 + p * 100 + k}" for k in range(45))
    return (f"פרק {ch} פסקה {p} " if rtl else f"Chapter {ch} paragraph {p}: ") + body + "."
def page(title, inner, rtl):
    d = ' dir="rtl"' if rtl else ""
    return f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xml:lang="{"he" if rtl else "en"}"{d}><head><title>{title}</title></head><body{d}>{inner}</body></html>'
def book(path, title, rtl):
    files, nav = [], []
    for c in range(1, 11):
        ps = [f"<p>{para(c, p, rtl)}</p>" for p in range(1, 61)]
        if c == 2 and not rtl:
            ps.insert(0, '<p><a href="c8.xhtml">Go to chapter eight</a></p><p><a href="c6.xhtml#s3">Go to the third part</a></p><p><a href="c7.xhtml#s0">Go to the opening words</a></p>')
        if c == 6 and not rtl:
            ps[20] = '<h2 id="s2">Sixth, second part</h2>' + ps[20]; ps[40] = '<h2 id="s3">Sixth, third part</h2>' + ps[40]
        if c == 7 and not rtl: ps[0] = ps[0].replace('<p>', '<p id="s0">', 1)
        name = f"פרק {c}" if rtl else f"Part {WORDS[c - 1]}"
        files.append((f"c{c}.xhtml", page(name, f"<h1>{name}</h1>" + "".join(ps), rtl)))
        nav.append((f"c{c}.xhtml", name))
        if c == 6 and not rtl: nav += [("c6.xhtml#s2", "Sixth, second part"), ("c6.xhtml#s3", "Sixth, third part")]
    lis = "".join(f'<li><a href="{h}">{n}</a></li>' for h, n in nav)
    navdoc = f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol>{lis}</ol></nav></body></html>'
    man = "".join(f'<item id="i{i}" href="{h}" media-type="application/xhtml+xml"/>' for i, (h, _) in enumerate(files))
    spine = "".join(f'<itemref idref="i{i}"/>' for i in range(len(files)))
    prog = ' page-progression-direction="rtl"' if rtl else ""
    opf = f'<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">trial-{"rtl" if rtl else "ltr"}{"-own" if OWN else ""}</dc:identifier><dc:title>{title}</dc:title><dc:creator>Nobody</dc:creator><dc:language>{"he" if rtl else "en"}</dc:language><meta property="dcterms:modified">2026-12-26T00:00:00Z</meta></metadata><manifest>{man}<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine{prog}>{spine}</spine></package>'
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/book.opf", opf); z.writestr("OEBPS/nav.xhtml", navdoc)
        for h, t in files: z.writestr("OEBPS/" + h, t)
book(out + "/trial-book.epub", "Trial Book", False)
book(out + "/trial-rtl.epub", "Trial Hebrew", True)
OWN = True
book(out + "/trial-ltr-own.epub", "Own English", False)
book(out + "/trial-rtl-own.epub", "Own Hebrew", True)

# One page that asks a server for everything a page can. The test listens on this Mac: plain on 47811, https on 47812.
import base64
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
def web():
    kinds = []
    for scheme, base in (("p", "http://127.0.0.1:47811"), ("l", "http://localhost:47811"), ("s", "https://127.0.0.1:47812")):
        u = lambda k: f"{base}/{scheme}-{k}"
        kinds.append((f'<link rel="stylesheet" href="{u("css")}"/><style>@font-face{{font-family:W{scheme};src:url("{u("font")}")}} .{scheme}{{font-family:W{scheme};background-image:url("{u("background")}")}}</style><script src="{u("script")}"></script>',
          f'<p class="{scheme}">words set in a font from the web</p><img src="{u("img")}" alt="web picture"/><audio src="{u("audio")}" preload="auto" controls="controls"></audio><video src="{u("video")}" preload="auto" width="40" height="30" poster="{u("poster")}"></video><iframe src="{u("iframe")}" width="40" height="30"></iframe><object data="{u("object")}" type="image/svg+xml"></object><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="20" height="20"><image xlink:href="{u("svg")}" width="20" height="20"/></svg><script>fetch("{u("fetch")}").catch(function(){{}});try{{new WebSocket("{base.replace("http", "ws")}/{scheme}-socket")}}catch(e){{}}</script>'))
    heads = "".join(k[0] for k in kinds); body = "".join(k[1] for k in kinds)
    own = '<h1>Web page</h1><p><img src="own.png" alt="own picture" width="120" height="120" id="own"/></p><p id="said">own picture waiting</p><p><a href="https://example.com/">A link to the web</a></p>'
    said = '<script>window.addEventListener("load",function(){});setInterval(function(){var i=document.getElementById("own");document.getElementById("said").textContent="own picture "+(i.complete&amp;&amp;i.naturalWidth>0?"shows":"missing")},500)</script>'
    doc = lambda h, b: f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Web</title>{h}</head><body>{b}</body></html>'
    paras = "".join(f"<p>{para(9, p, False)}</p>" for p in range(30))
    files = {"w1.xhtml": doc(heads, own + body + said + paras), "w2.xhtml": doc("", "<h1>Plain page</h1>" + paras)}
    opf = '<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">trial-web</dc:identifier><dc:title>Web Book</dc:title><dc:creator>Nobody</dc:creator><dc:language>en</dc:language><meta property="dcterms:modified">2026-12-26T00:00:00Z</meta></metadata><manifest><item id="a" href="w1.xhtml" media-type="application/xhtml+xml" properties="scripted remote-resources"/><item id="b" href="w2.xhtml" media-type="application/xhtml+xml"/><item id="p" href="own.png" media-type="image/png"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>'
    nav = '<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol><li><a href="w1.xhtml">Web page</a></li><li><a href="w2.xhtml">Plain page</a></li></ol></nav></body></html>'
    with zipfile.ZipFile(out + "/trial-web.epub", "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/book.opf", opf); z.writestr("OEBPS/nav.xhtml", nav); z.writestr("OEBPS/own.png", PNG)
        for n, t in files.items(): z.writestr("OEBPS/" + n, t)
web()
