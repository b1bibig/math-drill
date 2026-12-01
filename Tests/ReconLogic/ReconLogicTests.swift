import Foundation

var failures = 0
var passes = 0

func check(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
        passes += 1
    } else {
        failures += 1
        print("FAIL [\(line)] \(message)")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: UInt = #line) {
    if actual == expected {
        passes += 1
    } else {
        failures += 1
        print("FAIL [\(line)] \(message)\n  expected: \(expected)\n  actual:   \(actual)")
    }
}

// MARK: - Math < > escaping

do {
    let (html, unbalanced) = ReconHTML.escapeMathComparisons("<p>$x<a$ 이고 $b>2$</p>")
    checkEqual(html, "<p>$x\\lt a$ 이고 $b\\gt 2$</p>", "inline < > become \\lt / \\gt")
    check(!unbalanced, "balanced inline math")
}

do {
    let (html, _) = ReconHTML.escapeMathComparisons("$$\n0<x<1\n$$ 그리고 \\(a<b\\), \\[c>d\\]")
    checkEqual(html, "$$\n0\\lt x\\lt 1\n$$ 그리고 \\(a\\lt b\\), \\[c\\gt d\\]", "display, \\( \\) and \\[ \\] math")
}

do {
    let source = "<div class=\"problem\"><span class=\"num\">001</span><p>$x\\le 3$ 일 때</p></div>"
    let (html, unbalanced) = ReconHTML.escapeMathComparisons(source)
    checkEqual(html, source, "tags outside math are untouched")
    check(!unbalanced, "no math issue")
}

do {
    let source = "<svg viewBox=\"0 0 10 10\"><text x=\"1\" y=\"2\">$a<b$</text></svg><p>$y<1$</p>"
    let (html, _) = ReconHTML.escapeMathComparisons(source)
    checkEqual(html, "<svg viewBox=\"0 0 10 10\"><text x=\"1\" y=\"2\">$a<b$</text></svg><p>$y\\lt 1$</p>",
               "svg blocks are copied verbatim")
}

do {
    let (html, unbalanced) = ReconHTML.escapeMathComparisons("<p>가격 $5</p><p>$x<2$</p>")
    check(unbalanced, "a $ pairing across a closing tag is reported")
    check(html.contains("$x\\lt 2$"), "math after a stray $ is still escaped: \(html)")
}

do {
    let (html, unbalanced) = ReconHTML.escapeMathComparisons("<p>\\$100 and $a<b$</p>")
    checkEqual(html, "<p>\\$100 and $a\\lt b$</p>", "escaped dollar is not a delimiter")
    check(!unbalanced, "escaped dollar keeps parity")
}

do {
    let (html, unbalanced) = ReconHTML.escapeMathComparisons("<p>$x<1</p>")
    check(unbalanced, "unterminated inline math is reported")
    check(!html.contains("\\lt"), "unterminated math is not rewritten")
}

do {
    let (html, _) = ReconHTML.escapeMathComparisons("<p>a < b</p>")
    checkEqual(html, "<p>a < b</p>", "a bare < outside math is left for the sanitizer")
}

// MARK: - Reply cleanup

do {
    let reply = "여기 결과입니다.\n```html\n<div class=\"page-title\">88쪽</div>\n```\n끝"
    checkEqual(ReconHTML.extractFragment(from: reply), "<div class=\"page-title\">88쪽</div>", "code fence is unwrapped")
}

do {
    let reply = "<!DOCTYPE html><html><head><title>x</title></head><body><p>본문</p></body></html>"
    checkEqual(ReconHTML.extractFragment(from: reply), "<p>본문</p>", "document wrapper is removed")
}

do {
    let prepared = ReconHTML.prepare(reply: "```\n<p>$x<a$</p>\n```")
    checkEqual(prepared.html, "<p>$x<a$</p>", "prepare stores the editable fragment unescaped")
    check(!prepared.unbalancedMath, "prepare balanced")
    checkEqual(ReconHTML.renderable(prepared.html), "<p>$x\\lt a$</p>", "renderable escapes before sanitizing")
}

// MARK: - Sanitizer

do {
    let out = ReconSanitizer.sanitize("<p onclick=\"alert(1)\" class=\"x\">hi<script>alert(2)</script></p>")
    checkEqual(out, "<p class=\"x\">hi</p>", "event handlers and scripts removed")
}

do {
    let out = ReconSanitizer.sanitize("<iframe src=\"https://evil\">x<p>y</p></iframe><p>ok</p>")
    checkEqual(out, "<p>ok</p>", "iframe dropped with content")
}

do {
    let out = ReconSanitizer.sanitize("<a href=\"javascript:alert(1)\">link</a><b>bold</b>")
    checkEqual(out, "<b>bold</b>", "links removed")
}

do {
    let out = ReconSanitizer.sanitize("<img src=\"https://example.com/a.png\"><img src=\"data:image/jpeg;base64,AAAA\" alt=\"g\">")
    checkEqual(out, "<img src=\"data:image/jpeg;base64,AAAA\" alt=\"g\">", "only data:image img sources survive")
}

do {
    let out = ReconSanitizer.sanitize("<img src=\"data:image/svg+xml;base64,AAAA\">")
    checkEqual(out, "", "svg data URIs are rejected")
}

do {
    let out = ReconSanitizer.sanitize("<div style=\"background:url(https://x)\">a</div><span style=\"color:red\">[?]</span>")
    checkEqual(out, "<div>a</div><span style=\"color:red\">[?]</span>", "style with url() dropped, plain style kept")
}

do {
    let svg = "<svg viewBox=\"0 0 100 50\" width=\"200\"><defs><marker id=\"arr\" markerWidth=\"6\" markerHeight=\"6\" refX=\"3\" refY=\"3\" orient=\"auto\"><path d=\"M0,0 L6,3 L0,6 z\"/></marker></defs><line x1=\"0\" y1=\"0\" x2=\"50\" y2=\"0\" stroke=\"#000\" marker-end=\"url(#arr)\"/><text x=\"5\" y=\"20\">A</text></svg>"
    checkEqual(ReconSanitizer.sanitize(svg), svg, "safe svg passes through intact")
}

do {
    let out = ReconSanitizer.sanitize("<svg><foreignObject><p>x</p></foreignObject><use href=\"#a\"/><rect fill=\"url(https://x)\" width=\"1\"/></svg>")
    checkEqual(out, "<svg><rect width=\"1\"/></svg>", "foreignObject/use removed, remote url() fill dropped")
}

do {
    let out = ReconSanitizer.sanitize("<p>a < b &amp; c > d</p><unknown>kept</unknown><!-- comment -->")
    checkEqual(out, "<p>a &lt; b &amp; c &gt; d</p>kept", "stray < > escaped, unknown tags unwrapped, comments dropped")
}

do {
    let out = ReconSanitizer.sanitize("<p class=\"a\" title=\"t\" data-x=\"1\" STYLE=\"color:red\">x</p>")
    checkEqual(out, "<p class=\"a\" STYLE=\"color:red\">x</p>", "unknown attributes dropped")
}

do {
    let out = ReconSanitizer.sanitize("<p>x<style>body{}</style><SCRIPT>bad()</SCRIPT>y</p>")
    checkEqual(out, "<p>xy</p>", "style and uppercase script blocks removed")
}

do {
    let out = ReconSanitizer.sanitize("<p>end <script>never closed")
    checkEqual(out, "<p>end ", "unterminated script drops the rest")
}

do {
    let html = "<p>$x\\lt a$</p><div class=\"fig-missing\" data-desc=\"그래프\">[그림 생략: 그래프]</div>"
    checkEqual(ReconHTML.renderable(html), html, "renderable keeps escaped math and figure slots")
}

do {
    let out = ReconHTML.renderable("<p>$x<a$ <img src=x onerror=alert(1)></p>")
    checkEqual(out, "<p>$x\\lt a$ </p>", "renderable escapes math before sanitising")
}

// MARK: - Counters and figure slots

do {
    let html = "<p>a<span style=\"color:red\">[?]</span> b [?]</p>"
    checkEqual(ReconHTML.unknownMarkCount(html), 2, "[?] count")
    checkEqual(ReconHTML.unknownMarkCount("<p>none</p>"), 0, "[?] count zero")
}

do {
    let html = "<p>x</p><div class=\"fig-missing\" data-desc=\"포물선 그래프\">[그림 생략: 포물선 그래프]</div><p>y</p><div data-desc=\"삼각형\" class=\"fig-missing\">[그림 생략: 삼각형]</div>"
    checkEqual(ReconHTML.figureSlotCount(html), 2, "two figure slots")
    checkEqual(ReconHTML.figureSlotDescription(html, index: 1), "삼각형", "slot description from data-desc")
    let uri = "data:image/jpeg;base64,QUJD"
    guard let replaced = ReconHTML.replacingFigureSlot(in: html, index: 1, imageDataURI: uri) else {
        check(false, "replacement returned nil")
        exit(1)
    }
    checkEqual(ReconHTML.figureSlotCount(replaced), 1, "one slot left after replacement")
    check(replaced.contains("<img src=\"\(uri)\" alt=\"삼각형\">"), "image inserted: \(replaced)")
    check(replaced.contains("포물선 그래프"), "other slot untouched")
    checkEqual(ReconSanitizer.sanitize(replaced), replaced, "inserted figure survives the sanitizer")
    check(ReconHTML.replacingFigureSlot(in: html, index: 5, imageDataURI: uri) == nil, "out-of-range slot")
    check(ReconHTML.replacingFigureSlot(in: html, index: 0, imageDataURI: "https://x/y.jpg") == nil, "remote image refused")
}

// MARK: - Split crop geometry

do {
    let size = CGSize(width: 3000, height: 2000)
    let left = ReconSplit.cropRect(side: .left, imageSize: size, splitFraction: 0.5)
    let right = ReconSplit.cropRect(side: .right, imageSize: size, splitFraction: 0.5)
    let full = ReconSplit.cropRect(side: .full, imageSize: size, splitFraction: 0.5)
    checkEqual(left, CGRect(x: 0, y: 0, width: 1710, height: 2000), "left half + 7% overlap")
    checkEqual(right, CGRect(x: 1290, y: 0, width: 1710, height: 2000), "right half + 7% overlap")
    checkEqual(full, CGRect(x: 0, y: 0, width: 3000, height: 2000), "full page")
    check(left.maxX > right.minX, "halves overlap across the gutter")
}

do {
    let size = CGSize(width: 1000, height: 800)
    let left = ReconSplit.cropRect(side: .left, imageSize: size, splitFraction: 0.95)
    checkEqual(left.width, 770, "split clamps to 0.7 (+0.07 overlap)")
    let right = ReconSplit.cropRect(side: .right, imageSize: size, splitFraction: 0.05)
    checkEqual(right.minX, 230, "split clamps to 0.3 (-0.07 overlap)")
    let noOverlap = ReconSplit.cropRect(side: .left, imageSize: size, splitFraction: 0.5, overlap: 0)
    checkEqual(noOverlap.width, 500, "zero overlap")
    checkEqual(ReconSplit.clampSplit(.nan), 0.5, "NaN split falls back to the middle")
    checkEqual(ReconSplit.cropRect(side: .left, imageSize: .zero, splitFraction: 0.5), .zero, "empty image")
}

do {
    checkEqual(ReconSplit.fittedSize(CGSize(width: 4000, height: 3000), maxLongSide: 1568), CGSize(width: 1568, height: 1176), "downscale to long side")
    checkEqual(ReconSplit.fittedSize(CGSize(width: 800, height: 600), maxLongSide: 1568), CGSize(width: 800, height: 600), "never upscale")
}

do {
    let crop = CGRect(x: 1290, y: 0, width: 1710, height: 2000)
    let rect = NormalizedRect(x0: 100, y0: 250, x1: 600, y1: 500)
    checkEqual(ReconSplit.sourceRect(for: rect, inCrop: crop), CGRect(x: 1461, y: 500, width: 855, height: 500),
               "figure rect maps back to source pixels")
}

do {
    checkEqual(ReconSplit.sides(for: .single), [.full], "single → one page")
    checkEqual(ReconSplit.sides(for: .spread), [.left, .right], "spread → left, right")
}

// MARK: - Job model and planning

do {
    var job = ReconJob(target: .newBook)
    let a = ReconSource(id: UUID(), fileName: "a.jpg", pixelWidth: 3000, pixelHeight: 2000, layout: .spread)
    let b = ReconSource(id: UUID(), fileName: "b.jpg", pixelWidth: 2000, pixelHeight: 3000)
    job.sources = [a, b]
    job.rebuildPages()
    checkEqual(job.pages.map(\.side), [.left, .right, .full], "pages follow photo order, left before right")
    checkEqual(ReconPlanning.callCount(for: job.sources), 3, "one call per page")
    check(ReconPlanning.confirmationMessage(pageCount: 3, model: "haiku").hasPrefix("3쪽 → haiku 3회"), "confirmation text")

    job.pages[0].status = .done
    job.pages[0].html = "<p>kept</p>"
    let keptID = job.pages[0].id
    job.sources[1].layout = .spread
    job.rebuildPages()
    checkEqual(job.pages.count, 4, "re-split adds a page")
    checkEqual(job.pages[0].id, keptID, "existing finished page is reused")
    checkEqual(job.label(for: job.pages[3]), "사진 2 · 오른쪽", "page label")

    job.pages[1].status = .running
    job.resetInterruptedPages()
    checkEqual(job.pages[1].status, .pending, "interrupted pages restart")
}

do {
    var job = ReconJob(target: .append(bookID: UUID()))
    let source = ReconSource(id: UUID(), fileName: "a.jpg", pixelWidth: 10, pixelHeight: 10, layout: .spread)
    job.sources = [source]
    job.rebuildPages()
    var gate = ReconPlanning.gate(for: job)
    check(gate.isBlocked, "pending pages block the PDF")
    checkEqual(gate.unfinished, [1, 2], "unfinished page numbers")

    job.pages[0].status = .done
    job.pages[0].html = "<p>a [?] $x<1$</p><div class=\"fig-missing\" data-desc=\"d\">[그림 생략: d]</div>"
    job.pages[1].status = .failed
    gate = ReconPlanning.gate(for: job)
    checkEqual(gate.failed, [2], "failed page listed")
    check(gate.isBlocked, "failed page blocks")

    job.pages[1].status = .done
    job.pages[1].html = "<p>$broken</p>"
    job.pages[1].truncated = true
    gate = ReconPlanning.gate(for: job)
    check(!gate.isBlocked, "all done → not blocked")
    checkEqual(gate.unknownMarks, 1, "[?] total")
    checkEqual(gate.figureSlots, 1, "figure slots total")
    checkEqual(gate.truncated, [2], "truncated pages")
    checkEqual(gate.unbalancedMath, [2], "unbalanced math pages")
    check(gate.warningMessage?.contains("[?] 1개") == true, "warning mentions [?]")

    job.pages[1].html = "   "
    gate = ReconPlanning.gate(for: job)
    checkEqual(gate.empty, [2], "empty html blocks")
}

do {
    checkEqual(ReconPlanning.appendedRange(existingPageCount: 12, addedPageCount: 3), 12..<15, "appended pages follow the old ones")
    checkEqual(ReconPlanning.appendedRange(existingPageCount: 0, addedPageCount: 2), 0..<2, "append to empty")
    check(ReconPlanning.canAppend(to: .reconstructedPDF), "recon books accept appends")
    check(!ReconPlanning.canAppend(to: .scannedPDF), "scanned books are never rewritten")
    check(!ReconPlanning.canAppend(to: .importedPDF), "imported books are never rewritten")
    check(ReconPlanning.scopeText(side: .left, note: "88쪽").contains("LEFT page"), "left scope text")
    check(ReconPlanning.scopeText(side: .right, note: " ").hasSuffix("left edge."), "blank note omitted")
}

// MARK: - Job store round trip

do {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("recon-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var job = ReconJob(target: .append(bookID: UUID()))
    job.sources = [ReconSource(id: UUID(), fileName: "a.jpg", pixelWidth: 1, pixelHeight: 2)]
    job.rebuildPages()
    job.pages[0].html = "<p>$x\\lt 1$</p>"
    job.pages[0].status = .done
    try ReconJobStore.save(job, root: root)
    let loaded = ReconJobStore.load(jobID: job.id, root: root)
    check(loaded == job, "job round-trips through disk")
    var older = ReconJob(createdAt: Date(timeIntervalSinceNow: -60), target: .newBook)
    older.scopeNote = "older"
    try ReconJobStore.save(older, root: root)
    checkEqual(ReconJobStore.list(root: root).map(\.id), [job.id, older.id], "jobs listed newest first")
    ReconJobStore.delete(jobID: job.id, root: root)
    checkEqual(ReconJobStore.list(root: root).map(\.id), [older.id], "deleted job disappears")
    check(job.target.appendBookID != nil && older.target.appendBookID == nil, "append target id")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
