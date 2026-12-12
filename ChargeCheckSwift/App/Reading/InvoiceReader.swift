import UIKit
import Vision
import PDFKit
import ChargeCheckCore

struct ReadOutcome {
    var invoice: ParsedInvoice
    var passes: Int
    var rawText: String
}

/// Reads invoice photos on the phone with Apple's text reader (Vision). Works offline.
/// Every invoice is read twice – once normally and once from a high-contrast copy with
/// spelling help switched off – and the two reads are compared.
enum InvoiceReader {

    /// Words to help the reader spell: column headings plus the words in the price list.
    static func helpWords(_ items: [PriceItem]) -> [String] {
        var seen = Set<String>()
        var words = ["Quantity", "Description", "Unit", "Price", "Net", "Amount", "VAT", "Invoice", "Total", "Discount",
                     "Fillet", "Chicken", "Mayonnaise", "Tortilla", "Burger", "Halal", "Frozen", "Breading"]
        for word in words { seen.insert(word) }
        for item in items {
            for word in item.name.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
                let lettersOnly = word.count >= 4 && word.allSatisfy { $0.isASCII && $0.isLetter }
                if lettersOnly && seen.insert(word).inserted { words.append(word) }
            }
        }
        return Array(words.prefix(400))
    }

    /// Every piece of text on one picture, with where it sits (pixels, origin top-left).
    static func pieces(in image: CGImage, words: [String], correct: Bool, languages: [String]? = nil) -> [TextPiece] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = correct
        let wanted = languages ?? Regional.language.vision
        let supported = (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
        let usable = wanted.filter { supported.contains($0) }
        request.recognitionLanguages = usable.isEmpty ? ["en-US"] : usable
        if Regional.language.id != "en" || languages != nil { request.automaticallyDetectsLanguage = usable.isEmpty }
        request.minimumTextHeight = 0.006
        if correct && !words.isEmpty { request.customWords = words }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let width = Double(image.width), height = Double(image.height)
        var out: [TextPiece] = []
        for observation in request.results ?? [] {
            guard let best = observation.topCandidates(1).first else { continue }
            let tlx = Double(observation.topLeft.x) * width, tly = (1 - Double(observation.topLeft.y)) * height
            let trx = Double(observation.topRight.x) * width, try_ = (1 - Double(observation.topRight.y)) * height
            let blx = Double(observation.bottomLeft.x) * width, bly = (1 - Double(observation.bottomLeft.y)) * height
            let brx = Double(observation.bottomRight.x) * width, bry = (1 - Double(observation.bottomRight.y)) * height
            let w = ((trx - tlx) * (trx - tlx) + (try_ - tly) * (try_ - tly)).squareRoot()
            let h = ((blx - tlx) * (blx - tlx) + (bly - tly) * (bly - tly)).squareRoot()
            out.append(TextPiece(text: best.string, confidence: Double(best.confidence),
                                 x: (tlx + trx + blx + brx) / 4, y: (tly + try_ + bly + bry) / 4,
                                 width: w, height: h, angle: atan2(bry - bly, brx - blx)))
        }
        return out
    }

    private static func onePass(_ pages: [UIImage], book: PriceBook, words: [String], second: Bool) -> Pass {
        var text = ""
        var grids: [[[[String]]]] = []
        for page in pages {
            let picture = second ? page.highContrast() : page.cgImage
            guard let picture else { grids.append([]); continue }
            let found = pieces(in: picture, words: words, correct: !second)
            // a curled page: follow each printed line so no item loses its prices to the row above
            let rows = InvoiceParser.bestRows(from: found, known: book.knownWords)
            if !rows.isEmpty { text += rows + "\n" }
            // the same text as rows and columns, for the invoice engine
            grids.append([TableEngine.grid(from: found)])
        }
        return Pass(invoice: InvoiceParser.parseInvoice(text, known: book.knownWords), text: text, grids: grids)
    }

    /// One read of the photos: the usual reading, its text, and each page's tables as rows and columns.
    struct Pass {
        var invoice: ParsedInvoice
        var text: String
        /// Per page, the tables found on it (rows of cells).
        var grids: [[[[String]]]]
    }

    // MARK: - PDFs with real text

    /// The words on one PDF page, straight from its text (no reading mistakes possible). Scanned PDFs have none.
    static func pdfPieces(_ page: PDFKit.PDFPage) -> [TextPiece] {
        guard let text = page.string, !text.isEmpty else { return [] }
        let box = page.bounds(for: .mediaBox)
        let longest = max(box.width, box.height)
        guard longest > 0 else { return [] }
        let scale = 2400 / longest
        var pieces: [TextPiece] = []
        var word = ""
        var frame = CGRect.null
        func finish() {
            if !word.isEmpty, !frame.isNull {
                // PDF pages count up from the bottom; the reader counts down from the top
                pieces.append(TextPiece(text: word, confidence: 1,
                                        x: Double((frame.midX - box.minX) * scale), y: Double((box.maxY - frame.midY) * scale),
                                        width: Double(frame.width * scale), height: Double(frame.height * scale), angle: 0))
            }
            word = ""
            frame = .null
        }
        let ns = text as NSString
        for index in 0..<ns.length {
            let unit = ns.substring(with: NSRange(location: index, length: 1))
            if unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finish()
                continue
            }
            let bounds = page.characterBounds(at: index)
            if bounds.isEmpty || bounds.width.isNaN { word += unit; continue }
            if !frame.isNull {
                // a big gap or a new line also ends a word (PDFs often leave the spaces out between columns)
                let gap = bounds.minX - frame.maxX
                let otherLine = abs(bounds.midY - frame.midY) > max(bounds.height, frame.height) * 0.6
                if otherLine || gap > max(bounds.height, 2) * 0.9 || gap < -bounds.height * 2 { finish() }
            }
            word += unit
            frame = frame.isNull ? bounds : frame.union(bounds)
        }
        finish()
        return pieces
    }

    /// The invoice's text from a PDF made by the supplier's computer, or nil when it's a scan (just pictures).
    static func pdfText(_ data: Data) -> String? {
        guard let document = PDFDocument(data: data) else { return nil }
        var text = ""
        for index in 0..<min(document.pageCount, 10) {
            guard let page = document.page(at: index) else { continue }
            let rows = InvoiceParser.rows(from: pdfPieces(page))
            if !rows.isEmpty { text += rows + "\n" }
        }
        let digits = text.filter { $0.isASCII && $0.isNumber }.count
        return text.count > 60 && digits > 6 ? text : nil
    }

    // MARK: - Apple's table reader (iOS 26)

    /// Each page's tables as Apple's document reader found them: rows of cells, every cell kept in its own column.
    /// Empty before iOS 26 or when it finds no table.
    static func tableGrids(_ pages: [UIImage]) async -> [[[[String]]]] {
        guard #available(iOS 26.0, *) else { return [] }
        var out: [[[[String]]]] = []
        for page in pages {
            var tables: [[[String]]] = []
            if let picture = page.cgImage, let observations = try? await RecognizeDocumentsRequest().perform(on: picture) {
                for observation in observations {
                    for table in observation.document.tables {
                        tables.append(table.rows.map { row in
                            row.map { $0.content.text.transcript.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
                        })
                    }
                }
            }
            out.append(tables)
        }
        return out
    }

    /// The rows Apple's document reader found, as lines of text (for the usual reading to try too).
    static func tableText(_ grids: [[[[String]]]]) -> String {
        grids.flatMap { $0 }.flatMap { $0 }.map { $0.filter { !$0.isEmpty }.joined(separator: "  ") }.filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    // MARK: - The invoice engine

    /// The invoice engine across all pages: on each page, the table whose columns multiply out best (from Apple's table
    /// reader or rebuilt from the text); the pages' lines together; the printed amount they add up to.
    static func engine(_ candidates: [[[[String]]]], printedAmounts: [Double], known: Set<String>) -> EngineResult? {
        var result = EngineResult()
        for page in candidates {
            let readings = page.compactMap { TableEngine.read($0, known: known) }
            guard let best = readings.max(by: { ($0.verified, -$0.lines.count) < ($1.verified, -$1.lines.count) }),
                  best.verified > 0 else { continue }
            result.lines += best.lines
            result.verified += best.verified
            result.total += best.linesTotal
            result.vat = result.vat || best.columns.formula == .vatPercent
            if let stated = best.statedTotal { result.pageTotals.append(stated) }
        }
        guard !result.lines.isEmpty else { return nil }
        let total = Money.round2(result.total)
        result.total = total
        result.stated = (printedAmounts + result.pageTotals).first { abs($0 - total) <= max(0.011, total * 0.0005) }
        return result
    }

    /// What the last read decided (for the tests' log).
    nonisolated(unsafe) static var lastDecision = ""

    struct EngineResult {
        var lines: [ParsedLine] = []
        var verified = 0
        var vat = false
        var total = 0.0
        var stated: Double?
        var pageTotals: [Double] = []
        /// Every line checked by its own arithmetic, and together they make an amount printed on the invoice.
        var addsUp: Bool { stated != nil && verified == lines.count && !lines.isEmpty }
    }

    /// A printed total that can't be right (smaller than one of its own lines, e.g. "1,079,750" read as 1.07975) is
    /// replaced by the amount on the page that the lines add up to, or dropped so the invoice is checked by hand.
    static func plausibleTotal(_ invoice: ParsedInvoice, amounts: [Double]) -> ParsedInvoice {
        guard !invoice.lines.isEmpty else { return invoice }
        let biggestLine = invoice.lines.filter { $0.warn.isEmpty }.map { $0.qty * $0.unit }.max() ?? 0
        let sum = InvoiceMaths.linesTotal(invoice.lines)
        let matching = amounts.first { abs($0 - sum) <= max(0.011, sum * 0.0005) }
        var fixed = invoice
        if let total = invoice.printedTotal, total < biggestLine * 0.999 { fixed.printedTotal = matching }
        if let net = invoice.printedNet, net < biggestLine * 0.999 { fixed.printedNet = matching }
        return fixed
    }

    /// Nothing is shown as read correctly without proof from the invoice's own numbers. When the lines don't add up to
    /// an amount printed on it, a line the engine didn't confirm by its own arithmetic is marked to check, even if both
    /// reads agreed (two reads can make the same mistake, like swapping quantity and price).
    static func confirmLines(_ invoice: ParsedInvoice, engine: EngineResult?, amounts: [Double]) -> ParsedInvoice {
        guard !invoice.lines.isEmpty else { return invoice }
        let net = InvoiceMaths.linesTotal(invoice.lines)
        let gross = Money.round2(invoice.lines.pennySum { $0.qty * $0.unit * (1 + $0.vat / 100) })
        let printed = amounts + [invoice.printedNet, invoice.printedTotal].compactMap { $0 }
        if printed.contains(where: { abs($0 - net) <= max(0.011, net * 0.0005) || abs($0 - gross) <= max(0.011, gross * 0.0005) }) {
            return invoice
        }
        let proven = (engine?.lines ?? []).filter { $0.reads == 2 && $0.warn.isEmpty }
        var checked = invoice
        for index in checked.lines.indices where checked.lines[index].reads == 2 && checked.lines[index].warn.isEmpty {
            let line = checked.lines[index]
            if proven.contains(where: { abs($0.qty - line.qty) < 0.001 && abs($0.unit - line.unit) <= 0.011 }) { continue }
            checked.lines[index].reads = 1
            checked.lines[index].warn = String(localized: "Couldn't confirm this line from the invoice's own numbers – check it.")
        }
        return checked
    }

    /// Uses the engine's lines when its arithmetic shows they're right and the usual reading can't show the same.
    static func apply(_ engine: EngineResult?, to invoice: ParsedInvoice) -> (invoice: ParsedInvoice, used: Bool) {
        guard let engine else { return (invoice, false) }
        let usualAddsUp = !invoice.lines.isEmpty && [invoice.printedNet, invoice.printedTotal].compactMap { $0 }.contains {
            abs(InvoiceMaths.linesTotal(invoice.lines) - $0) <= max(0.011, $0 * 0.0005)
        }
        let mostlyChecked = engine.verified >= 2 && Double(engine.verified) >= Double(engine.lines.count) * 0.8
        guard engine.addsUp || (mostlyChecked && !usualAddsUp) else { return (invoice, false) }
        var better = invoice
        better.lines = engine.lines
        if let stated = engine.stated {
            // the invoice total is the amount the lines add up to, never a balance printed next to it
            let near: (Double?) -> Bool = { value in value.map { abs($0 - stated) <= max(0.011, stated * 0.0005) } ?? false }
            if engine.vat {
                better.printedTotal = stated
                if let net = better.printedNet, net >= stated { better.printedNet = nil }
            } else if !near(better.printedNet) && !near(better.printedTotal) {
                // VAT added under the lines (UK): keep a printed total up to 25% above them; anything else is not the total
                if let total = better.printedTotal, total > stated, total <= stated * 1.25 {
                    better.printedNet = stated
                } else {
                    better.printedNet = stated
                    better.printedTotal = stated
                }
            }
        }
        return (better, true)
    }

    /// How far the lines are from the printed net total (smaller is better). Without a printed total, more lines is better.
    private static func distance(_ lines: [ParsedLine], printedNet: Double?) -> Double {
        guard let printedNet, printedNet > 0 else { return -Double(lines.count) }
        let net = lines.reduce(0.0) { $0 + Money.round2($1.qty * $1.unit) }
        return abs(Money.round2(net) - printedNet)
    }

    /// Uses the table reader's lines when they fit the invoice better than the normal read.
    private static func betterLines(_ invoice: ParsedInvoice, tableText: String, book: PriceBook) -> ParsedInvoice {
        guard !tableText.isEmpty else { return invoice }
        let table = InvoiceParser.parseInvoice(tableText, known: book.knownWords).lines
        guard !table.isEmpty else { return invoice }
        let now = distance(invoice.lines, printedNet: invoice.printedNet)
        let then = distance(table, printedNet: invoice.printedNet)
        if then < now - 0.005 || (abs(then - now) <= 0.005 && table.count > invoice.lines.count) {
            var better = invoice
            better.lines = table
            return better
        }
        return invoice
    }

    /// Reads one invoice (one or more pages). Runs away from the main thread.
    static func read(pages: [UIImage], pdf: Data? = nil, book: PriceBook, knownSuppliers: [String], doubleCheck: Bool = true,
                     progress: @escaping @Sendable (String) -> Void) async -> ReadOutcome {
        // a PDF the supplier's computer made already holds the exact text: nothing to misread
        if let pdf, let text = pdfText(pdf) {
            progress(String(localized: "Reading the PDF's text…"))
            var invoice = InvoiceParser.parseInvoice(text, known: book.knownWords)
            // the invoice engine on the PDF's own text, laid out as rows and columns
            if let document = PDFDocument(data: pdf) {
                let grids = (0..<min(document.pageCount, 10)).map { index in
                    document.page(at: index).map { [TableEngine.grid(from: pdfPieces($0))] } ?? []
                }
                invoice = apply(Self.engine(grids, printedAmounts: TableEngine.amounts(in: text), known: book.knownWords), to: invoice).invoice
            }
            if !invoice.lines.isEmpty {
                invoice.supplier = InvoiceParser.bestSupplier([invoice.supplier], known: knownSuppliers)
                for index in invoice.lines.indices { invoice.lines[index].reads = 2 }
                return ReadOutcome(invoice: invoice, passes: 2, rawText: text)
            }
        }
        // a photo of the page at an angle is flattened first (gallery photos aren't, unlike document-camera scans)
        var prepared = pages.map { $0.prepared().flattened() }
        let words = helpWords(book.items)
        progress(doubleCheck ? String(localized: "Reading invoice (1 of 2)…") : String(localized: "Reading invoice…"))
        // speed: the double-check read starts at the same time as the first read, instead of after it
        let upright = prepared
        async let earlySecond: Pass? = doubleCheck
            ? onePass(upright, book: book, words: words, second: true) : nil
        var wasTurned = false
        var first = onePass(prepared, book: book, words: words, second: false)
        let uprightEngine = Self.engine(first.grids, printedAmounts: [], known: book.knownWords)
        if first.invoice.lines.count < 2 && prepared.count == 1 && (uprightEngine?.verified ?? 0) < 2 {
            // perhaps the photo is on its side or upside down
            for turns in [1, 3, 2] {
                progress(String(localized: "Trying the photo another way round…"))
                let turned = [pages[0].prepared(quarterTurns: turns)]
                let attempt = onePass(turned, book: book, words: words, second: false)
                if attempt.invoice.lines.count > first.invoice.lines.count {
                    first = attempt
                    prepared = turned
                    wasTurned = true
                }
                if first.invoice.lines.count >= 2 { break }
            }
        }
        // speed: the table reader (iOS 26) runs while the double-check finishes
        let finalPages = prepared
        var wantTable = false
        if #available(iOS 26.0, *) { wantTable = true }
        async let tables = wantTable ? tableGrids(finalPages) : []
        let wantSecond = doubleCheck && !first.invoice.lines.isEmpty
        if wantSecond { progress(String(localized: "Double-checking (2 of 2)…")) }
        var second = await earlySecond
        // the photo had to be turned round: the early double-check read it the wrong way up, so read it again
        if wantSecond && wasTurned { second = onePass(finalPages, book: book, words: words, second: true) }
        let documentTables = await tables
        first.invoice = betterLines(first.invoice, tableText: tableText(documentTables), book: book)
        var merged = first.invoice
        var passes = 1
        if wantSecond, let second {
            merged = InvoiceParser.mergeReads(first.invoice, second.invoice, knownSuppliers: knownSuppliers)
            passes = 2
        } else {
            merged.supplier = InvoiceParser.bestSupplier([merged.supplier], known: knownSuppliers)
        }
        // the invoice engine: every table it can find on each page (Apple's table reader, and the text of both reads
        // as rows and columns); its lines are used when their arithmetic proves them
        var candidates: [[[[String]]]] = finalPages.indices.map { page in
            (documentTables.indices.contains(page) ? documentTables[page] : []) + (first.grids.indices.contains(page) ? first.grids[page] : [])
                + (second.map { $0.grids.indices.contains(page) ? $0.grids[page] : [] } ?? [])
        }
        if candidates.isEmpty { candidates = [[]] }
        let amounts = TableEngine.amounts(in: first.text + "\n" + (second?.text ?? ""))
        let engineResult = Self.engine(candidates, printedAmounts: amounts, known: book.knownWords)
        let applied = apply(engineResult, to: merged)
        Self.lastDecision = "candidates \(candidates.map(\.count)) engine " + (engineResult.map {
            "verified \($0.verified)/\($0.lines.count) total \($0.total) stated \($0.stated.map { "\($0)" } ?? "none") addsUp \($0.addsUp)"
        } ?? "none") + " usual \(merged.lines.count) lines used \(applied.used) turned \(wasTurned)"
        merged = applied.invoice
        if applied.used { passes = 2 }
        merged = plausibleTotal(merged, amounts: amounts)
        merged = confirmLines(merged, engine: engineResult, amounts: amounts)
        var rawText = first.text
        if merged.invNo.isEmpty || merged.date.isEmpty {
            // the invoice number and date are usually at the top, often under Arabic labels that the
            // English reader skips: read the top of the first page again in Arabic and English
            progress(String(localized: "Finding the invoice number and date…"))
            let header = headerText(finalPages)
            if !header.isEmpty {
                let found = InvoiceParser.parseInvoice(header)
                if merged.invNo.isEmpty { merged.invNo = found.invNo }
                if merged.date.isEmpty { merged.date = found.date }
                rawText = header + "\n" + rawText
            }
        }
        return ReadOutcome(invoice: merged, passes: passes, rawText: rawText)
    }

    /// The top of the first page read in Arabic and English (the invoice number and date live there).
    static func headerText(_ pages: [UIImage]) -> String {
        guard let image = pages.first?.cgImage else { return "" }
        let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: Int(Double(image.height) * 0.4))) ?? image
        var languages = ["ar-SA", "ars-SA"]
        for code in Regional.language.vision where !languages.contains(code) { languages.append(code) }
        if !languages.contains("en-GB") { languages.append("en-GB") }
        return InvoiceParser.rows(from: pieces(in: top, words: [], correct: true, languages: languages))
    }
}
