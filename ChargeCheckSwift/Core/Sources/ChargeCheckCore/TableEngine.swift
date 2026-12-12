import Foundation

/// How a line's money works out on this invoice: quantity × price = line total, sometimes with a discount or VAT.
public enum TableFormula: String, Equatable, Sendable {
    /// qty × price = total
    case plain
    /// qty × price − discount = total
    case discountAmount
    /// qty × price × (1 − discount%) = total
    case discountPercent
    /// qty × price × (1 + VAT%) = total
    case vatPercent
}

/// Which column is which, found from the numbers themselves (and the headings, when there are any).
public struct TableColumns: Equatable, Sendable {
    public var name: Int?
    public var qty: Int
    public var price: Int
    public var total: Int
    /// A discount (amount or %) or VAT % column, for the formulas that use one.
    public var extra: Int?
    /// Free items ("bonus") – never read as a quantity or price.
    public var bonus: Int?
    public var formula: TableFormula
}

/// An invoice table read by `TableEngine`.
public struct TableReading: Equatable, Sendable {
    public var lines: [ParsedLine]
    public var columns: TableColumns
    /// Lines whose quantity × price really equals the line total printed on the invoice.
    public var verified: Int
    /// Every line's total added up.
    public var linesTotal: Double
    /// An amount printed on the invoice that equals `linesTotal`: the invoice total, found by arithmetic, not by its label
    /// (so a previous or new balance printed next to it is never taken for the total).
    public var statedTotal: Double?
    /// Free items found in a bonus column: line description → how many.
    public var free: [String: Double]

    /// Every line checked by arithmetic, and the lines add up to an amount printed on the invoice.
    public var addsUp: Bool { statedTotal != nil && verified == lines.count && !lines.isEmpty }
}

/// The invoice table reader. It needs no training on suppliers' layouts and no word list: in every language and every
/// column order, one column times another equals a third (quantity × price = line total). It finds those columns from the
/// numbers, then the item name; headings only break ties. A line is only trusted when its own arithmetic works, and the
/// invoice total is the printed amount the lines add up to. Anything that doesn't add up is marked to check.
public enum TableEngine {
    // MARK: reading a table

    /// Reads the table in `rows` (each row's cells, left to right as printed). `printedAmounts`: other amounts printed on
    /// the page (under the table), to find the invoice total among. nil when no columns multiply out.
    public static func read(_ rows: [[String]], printedAmounts: [Double] = [], known: Set<String> = []) -> TableReading? {
        let printedWidth = rows.map(\.count).max() ?? 0
        guard printedWidth >= 2 else { return nil }
        // one more, always empty column: the quantity when no quantity column could be read at all (red ink, faint
        // print) – then each quantity is the line total ÷ the price, only when that's a whole number
        let width = printedWidth + 1
        let noQty = printedWidth
        let grid = rows.map { row in (row + Array(repeating: "", count: width - row.count)).map(tidy) }
        let numbers = grid.map { row in row.map(number) }
        // the data rows: two numbers or more
        let data = grid.indices.filter { r in numbers[r].compactMap { $0 }.count >= 2 }
        guard !data.isEmpty else { return nil }
        // the heading row: the last row above the data with words in most of its cells
        let headerRow = grid.indices.last { r in
            r < data[0] && grid[r].filter { !$0.isEmpty }.count >= 2
                && grid[r].filter { $0.contains(where: \.isLetter) }.count * 2 >= grid[r].filter { !$0.isEmpty }.count
        }
        let heads = (0..<width).map { c in headerRow.map { TextTools.norm(grid[$0][c]) } ?? "" }

        // columns that hold numbers (not dates, batch codes or words) in most data rows
        let numeric = (0..<width).filter { c in
            let filled = data.filter { !grid[$0][c].isEmpty }
            guard filled.count * 2 >= data.count else { return false }
            let nums = filled.filter { numbers[$0][c] != nil }.count
            return nums * 10 >= filled.count * 7
        }
        guard numeric.count >= 2 else { return nil }
        // a discount or VAT column can be mostly empty (the reader misses lone zeros): any column with a few numbers
        let sparse = (0..<width).filter { c in
            !numeric.contains(c) && data.contains { numbers[$0][c] != nil } && data.allSatisfy { r in grid[r][c].isEmpty || numbers[r][c] != nil }
        }

        // 1. the columns that multiply out, in the most rows
        var best: (cols: TableColumns, matches: Int, score: Double)?
        func consider(_ cols: TableColumns) {
            var matches = 0
            for r in data {
                guard let p = numbers[r][cols.price], let t = numbers[r][cols.total], t != 0 else { continue }
                var extra = cols.extra.flatMap { numbers[r][$0] }
                // the reader often misses a lone digit: a quantity worked out from total ÷ price, when it's a whole number
                guard let q = numbers[r][cols.qty] ?? inferredQty(p: p, t: t, extra: extra, formula: cols.formula) else { continue }
                if extra == nil, cols.extra != nil { extra = inferredPercent(q: q, p: p, t: t, formula: cols.formula) }
                if works(q: q, p: p, t: t, extra: extra, formula: cols.formula) { matches += 1 }
            }
            guard matches > 0, matches * 2 >= data.count else { return }
            var score = Double(matches) * 10
            // headings, and the shape of quantities (whole, small) break ties
            if has(heads[cols.qty], qtyWords) { score += 3 }
            if has(heads[cols.price], priceWords) { score += 3 }
            if has(heads[cols.total], totalWords) { score += 3 }
            if has(heads[cols.qty], priceWords + totalWords) || has(heads[cols.price], qtyWords) { score -= 4 }
            if let bonusCol = (0..<width).first(where: { has(heads[$0], bonusWords) }), [cols.qty, cols.price, cols.total].contains(bonusCol) { score -= 8 }
            score += wholeShare(cols.qty, numbers, data) - wholeShare(cols.price, numbers, data) * 0.5
            if cols.formula != .plain { score -= 5 }   // the simplest explanation first
            if cols.qty == noQty { score -= 6 }        // a quantity column that was read beats one worked out
            if best == nil || score > best!.score || (score == best!.score && matches > best!.matches) {
                best = (cols, matches, score)
            }
        }
        for t in numeric {
            for a in numeric where a != t {
                for b in numeric where b != t && b != a {
                    consider(TableColumns(name: nil, qty: a, price: b, total: t, extra: nil, bonus: nil, formula: .plain))
                }
            }
        }

        // nothing plain: perhaps a discount or VAT column comes in between
        if best == nil || best!.matches * 10 < data.count * 8 {
            for t in numeric {
                for a in numeric where a != t {
                    for b in numeric where b != t && b != a {
                        for e in numeric + sparse where e != t && e != a && e != b {
                            for formula in [TableFormula.discountAmount, .discountPercent, .vatPercent] {
                                consider(TableColumns(name: nil, qty: a, price: b, total: t, extra: e, bonus: nil, formula: formula))
                            }
                        }
                    }
                }
            }
        }
        // last: no quantity column read at all – price and total alone, quantities worked out
        if best == nil || best!.matches * 10 < data.count * 8 {
            for t in numeric {
                for b in numeric where b != t {
                    consider(TableColumns(name: nil, qty: noQty, price: b, total: t, extra: nil, bonus: nil, formula: .plain))
                }
            }
        }
        guard var cols = best?.cols else { return nil }

        // 2. the item name: the words column the heading says, else the one with the most different, wordy entries
        let used = Set([cols.qty, cols.price, cols.total] + [cols.extra].compactMap { $0 })
        let wordy = (0..<width).filter { c in !used.contains(c) && !numeric.contains(c) }
        cols.name = wordy.first { has(heads[$0], nameWords) } ?? wordy.max { nameScore($0, grid, data) < nameScore($1, grid, data) }
        if let name = cols.name, nameScore(name, grid, data) <= 0 { cols.name = nil }
        cols.bonus = (0..<width).first { c in !used.contains(c) && c != cols.name && has(heads[c], bonusWords) }

        // 3. the lines
        var lines: [ParsedLine] = []
        var totals: [Double] = []
        var free: [String: Double] = [:]
        var verified = 0
        let lastData = data.last!
        for r in grid.indices where r != headerRow {
            let row = grid[r]
            let name = cols.name.map { row[$0] } ?? row.enumerated().filter { !used.contains($0.offset) && numbers[r][$0.offset] == nil }
                .map(\.element).filter { $0.contains(where: \.isLetter) }.joined(separator: " ")
            let p = numbers[r][cols.price], t = numbers[r][cols.total]
            var extraValue = cols.extra.flatMap { numbers[r][$0] }
            let q = numbers[r][cols.qty] ?? p.flatMap { p in t.flatMap { inferredQty(p: p, t: $0, extra: extraValue, formula: cols.formula) } }
            if extraValue == nil, cols.extra != nil, let q, let p, let t { extraValue = inferredPercent(q: q, p: p, t: t, formula: cols.formula) }
            let isData = data.contains(r) || (q != nil && p != nil && t != nil)
            // a name that runs onto a second row: words only, right after a line
            if !isData, !lines.isEmpty, r <= lastData, !name.isEmpty, numbers[r].allSatisfy({ $0 == nil }),
               row.filter({ !$0.isEmpty }).count <= 2 {
                lines[lines.count - 1].desc += " " + name
                lines[lines.count - 1].raw += " " + name
                continue
            }
            guard isData, name.contains(where: \.isLetter), !isTotalRow(name) else { continue }
            let extra = extraValue
            // a table cell holds just the name: kept whole, strength and size included (PARADOL 125MG ≠ PARADOL 500MG)
            let desc = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            var line = ParsedLine(qty: q ?? 1, desc: desc, raw: name, unit: p ?? 0)
            if let q, let p, let t, t != 0, works(q: q, p: p, t: t, extra: extra, formula: cols.formula) {
                verified += 1
                line.reads = 2
                switch cols.formula {
                case .plain, .vatPercent: break
                case .discountAmount, .discountPercent: line.unit = Money.round2(t / q)   // what each one really cost
                }
                if cols.formula == .vatPercent { line.vat = extra ?? 0 }
                totals.append(t)
            } else {
                // the printed numbers don't multiply out (a misread, or a missing number): never trusted as read
                if p == nil, let q, let t, q != 0 { line.unit = Money.round2(t / q) }
                line.reads = 1
                line.warn = CoreText.t("Quantity × price doesn't equal the line total printed on the invoice – check this line.")
                totals.append(t ?? Money.round2(line.qty * line.unit))
            }
            if let bonus = cols.bonus, let n = numbers[r][bonus], n > 0 { free[line.desc, default: 0] += n }
            lines.append(line)
        }
        guard !lines.isEmpty else { return nil }
        let linesTotal = Money.round2(totals.pennySum { $0 })
        // 4. the invoice total: a printed amount the lines add up to (under the table, or anywhere on the page)
        let below = grid.indices.filter { $0 > lastData }.flatMap { numbers[$0].compactMap { $0 } }
        let stated = (below + printedAmounts).first { abs($0 - linesTotal) <= max(0.011, abs(linesTotal) * 0.0005) }
        // every quantity worked out (none read): only trusted when the lines add up to the printed total
        if cols.qty == noQty && stated == nil {
            for index in lines.indices where lines[index].reads == 2 {
                lines[index].reads = 1
                lines[index].warn = CoreText.t("Quantity × price doesn't equal the line total printed on the invoice – check this line.")
            }
            verified = 0
        }
        return TableReading(lines: lines, columns: cols, verified: verified, linesTotal: linesTotal, statedTotal: stated, free: free)
    }

    /// A discount or VAT % whose cell wasn't read: worked out from qty × price and the total, only when it's a round
    /// rate (5%, 12.5%, 20%…). A misread total gives an odd rate, so it isn't trusted.
    static func inferredPercent(q: Double, p: Double, t: Double, formula: TableFormula) -> Double? {
        guard q > 0, p > 0, t > 0 else { return nil }
        let ratio = t / (q * p)
        let rate: Double
        switch formula {
        case .discountPercent: rate = (1 - ratio) * 100
        case .vatPercent: rate = (ratio - 1) * 100
        case .plain, .discountAmount: return nil
        }
        let halves = (rate * 2).rounded() / 2
        let limit = formula == .vatPercent ? 30.0 : 60.0
        guard halves > 0, halves <= limit, abs(rate - halves) <= max(0.05, 100 * 0.011 / max(t, 0.01)) else { return nil }
        return halves
    }

    /// The quantity when its cell wasn't read: total ÷ price, only when that's a whole number (or a half).
    static func inferredQty(p: Double, t: Double, extra: Double?, formula: TableFormula) -> Double? {
        guard p > 0, t > 0 else { return nil }
        let factor: Double
        switch formula {
        case .plain, .discountAmount: factor = 1
        case .discountPercent: factor = 1 - (extra ?? 0) / 100
        case .vatPercent: factor = 1 + (extra ?? 0) / 100
        }
        let base = formula == .discountAmount ? t + (extra ?? 0) : t
        let q = base / (p * factor)
        let halves = (q * 2).rounded() / 2
        guard halves >= 0.5, halves <= 100_000, abs(q - halves) <= max(0.002, halves * 0.0005) else { return nil }
        return halves
    }

    /// qty × price = total, allowing the rounding printed invoices use (to the penny, or to whole units of the currency).
    static func works(q: Double, p: Double, t: Double, extra: Double?, formula: TableFormula) -> Bool {
        guard q > 0, p >= 0, abs(q) < 1_000_000 else { return false }
        let expected: Double
        switch formula {
        case .plain: expected = q * p
        // lines with no discount or 0% VAT (food) count too: the column is still that column
        // an empty discount or VAT cell is none (the reader also misses a lone "0")
        case .discountAmount:
            // a discount is never more than what's left to pay (else the discount and total columns could be swapped)
            let extra = extra ?? 0
            guard extra >= 0, extra <= t else { return false }
            expected = q * p - extra
        case .discountPercent:
            let extra = extra ?? 0
            guard extra >= 0, extra < 100 else { return false }
            expected = q * p * (1 - extra / 100)
        case .vatPercent:
            let extra = extra ?? 0
            guard extra >= 0, extra <= 30 else { return false }
            expected = q * p * (1 + extra / 100)
        }
        // a quantity of 1 with price = total multiplies out for any two equal columns: only count it when they really match
        let tolerance = max(0.011, abs(t) * 0.0005, (abs(t) >= 1000 && t.rounded() == t) ? 0.5 : 0)
        return abs(expected - t) <= tolerance
    }

    // MARK: cells

    /// A cell as an amount: "1,211.70", "4.394,25", "١٢٫٥", "9,800.00 IQD", "£4.50". nil for words, dates, codes.
    public static func number(_ cell: String) -> Double? {
        // Arabic digits: the reader mixes up ٬ (thousands) and ٫ (decimal) – a mark before exactly three digits is thousands
        let arabic = cell.unicodeScalars.contains { (0x0660...0x0669).contains($0.value) || (0x06F0...0x06F9).contains($0.value) }
        var s = InvoiceParser.westernDigits(cell).trimmingCharacters(in: .whitespaces)
        if arabic { s = Rx.replace(s, "[.,](?=[0-9]{3}(?![0-9]))", "") }
        guard !s.isEmpty, !isDate(s) else { return nil }
        // a currency written next to the amount
        for mark in currencyMarks { s = s.replacingOccurrences(of: mark, with: "", options: .caseInsensitive) }
        s = s.replacingOccurrences(of: "\u{00A0}", with: "").replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "")
        var negative = false
        if s.hasPrefix("-") || s.hasPrefix("−") || (s.hasPrefix("(") && s.hasSuffix(")")) {
            negative = true
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "-−()"))
        }
        if s.hasSuffix("-") { negative = true; s.removeLast() }
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }), s.first!.isNumber, s.last!.isNumber else { return nil }
        // a code like 0014 or 250912 is still a number; columns that are codes fail the arithmetic, so that's safe
        let lastDot = s.lastIndex(of: "."), lastComma = s.lastIndex(of: ",")
        var plain: String
        if let dot = lastDot, let comma = lastComma {
            // both: the later one is the decimal point
            plain = dot > comma ? s.replacingOccurrences(of: ",", with: "") : s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        } else if lastComma == nil && s.filter({ $0 == "." }).count >= 2 && (s.split(separator: ".").last?.count ?? 0) <= 2 {
            // 4.394.25: a comma read as a dot – the last one is the decimal point
            let groups = s.split(separator: ".")
            plain = groups.dropLast().joined() + "." + groups.last!
        } else if lastDot == nil && s.filter({ $0 == "," }).count >= 2 && (s.split(separator: ",").last?.count ?? 0) <= 2 {
            // 4,394,25: the same with commas
            let groups = s.split(separator: ",")
            plain = groups.dropLast().joined() + "." + groups.last!
        } else if let comma = lastComma {
            let after = s.distance(from: comma, to: s.endIndex) - 1
            let groups = s.split(separator: ",")
            // 1,234 or 12,345,678: thousands. 4,50: a decimal comma
            plain = (after == 3 && groups.dropFirst().allSatisfy { $0.count == 3 }) ? s.replacingOccurrences(of: ",", with: "")
                : (groups.count == 2 ? s.replacingOccurrences(of: ",", with: ".") : s.replacingOccurrences(of: ",", with: ""))
        } else if lastDot != nil {
            let groups = s.split(separator: ".")
            // 1.234.567: thousands with dots
            plain = groups.count > 2 && groups.dropFirst().allSatisfy({ $0.count == 3 }) ? s.replacingOccurrences(of: ".", with: "") : s
        } else {
            plain = s
        }
        guard let value = Double(plain), value.isFinite else { return nil }
        return negative ? -value : value
    }

    /// 2027-11-01, 01/11/2027, 1.11.27 – a date, never an amount.
    public static func isDate(_ cell: String) -> Bool {
        let s = InvoiceParser.westernDigits(cell).trimmingCharacters(in: .whitespaces)
        return Rx.test(s, "^[0-9]{4}[-/.][0-9]{1,2}[-/.][0-9]{1,2}$") || Rx.test(s, "^[0-9]{1,2}[-/][0-9]{1,2}[-/][0-9]{2,4}$")
            || Rx.test(s, "^[0-9]{1,2}\\.[0-9]{1,2}\\.[0-9]{4}$") || Rx.test(s, "^[0-9]{1,2}/[0-9]{4}$")
    }

    /// Every amount in a piece of text (to find the invoice total among).
    public static func amounts(in text: String) -> [Double] {
        text.components(separatedBy: .newlines).flatMap { line in
            InvoiceParser.westernDigits(line).components(separatedBy: CharacterSet(charactersIn: " \t:")).compactMap { token -> Double? in
                guard let value = number(token), value > 0, token.contains(where: { $0 == "." || $0 == "," }) || value >= 10 else { return nil }
                return value
            }
        }
    }

    static func tidy(_ cell: String) -> String {
        cell.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func has(_ head: String, _ words: [String]) -> Bool {
        !head.isEmpty && words.contains { head.contains(TextTools.norm($0)) }
    }

    private static func wholeShare(_ c: Int, _ numbers: [[Double?]], _ data: [Int]) -> Double {
        let values = data.compactMap { numbers[$0][c] }
        guard !values.isEmpty else { return 0 }
        return Double(values.filter { $0 == $0.rounded() && $0 < 10_000 }.count) / Double(values.count)
    }

    /// How much a column looks like item names: different from row to row, and wordy.
    private static func nameScore(_ c: Int, _ grid: [[String]], _ data: [Int]) -> Double {
        let cells = data.map { grid[$0][c] }.filter { $0.contains(where: \.isLetter) }
        guard !cells.isEmpty else { return 0 }
        let distinct = Double(Set(cells.map(TextTools.norm)).count) / Double(data.count)
        let letters = Double(cells.reduce(0) { $0 + $1.filter(\.isLetter).count }) / Double(cells.count)
        return distinct * letters
    }

    private static func isTotalRow(_ name: String) -> Bool {
        let n = TextTools.norm(name)
        return ["subtotal", "sub total", "total", "المجموع", "الاجمالي", "الإجمالي", "کۆی گشتی", "gesamt", "summe", "total ht", "total ttc"]
            .map(TextTools.norm).contains { n == $0 || n.hasPrefix($0 + " ") }
    }

    // headings in the five languages (and the misspellings suppliers print, like "Bouns")
    static let qtyWords = ["qty", "quantity", "quan", "qnt", "pcs", "units", "الكمية", "كمية", "العدد", "عدد", "بڕ", "ژمارە", "دانە", "menge", "anzahl", "stk", "qté", "qte", "quantité", "quantite"]
    static let priceWords = ["price", "rate", "cost", "السعر", "سعر", "المفرد", "نرخ", "preis", "prix", "p.u"]
    static let totalWords = ["total", "amount", "value", "line", "الإجمالي", "الاجمالي", "المجموع", "المبلغ", "القيمة", "کۆ", "gesamt", "betrag", "summe", "montant"]
    static let nameWords = ["item", "name", "description", "product", "desc", "particular", "الصنف", "المادة", "اسم", "البيان", "المنتج", "ناو", "کاڵا", "بەرهەم", "artikel", "bezeichnung", "beschreibung", "produit", "désignation", "designation", "article", "libellé"]
    static let bonusWords = ["bonus", "bouns", "free", "foc", "gift", "بونص", "مجاني", "هدية", "بلاش", "gratis", "gratuit", "offert"]
    static let currencyMarks = ["IQD", "د.ع", "دينار", "USD", "GBP", "EUR", "€", "£", "$"]

    // MARK: tables from loose text

    /// The rows and columns of a page from the pieces of text Apple's reader found, for when its table reader isn't there
    /// (before iOS 26) or finds no table. Numbers in a piece become cells of their own; words stay together.
    public static func grid(from pieces: [TextPiece]) -> [[String]] {
        struct Cell { var text: String; var left: Double; var right: Double; var y: Double; var h: Double; var split = false }
        var cells: [Cell] = []
        for piece in pieces where !piece.text.trimmingCharacters(in: .whitespaces).isEmpty {
            let before = cells.count
            let text = piece.text
            let length = Double(max(1, text.count))
            let left = piece.x - piece.width / 2
            func place(_ part: String, _ start: Int, _ end: Int) {
                cells.append(Cell(text: part, left: left + piece.width * Double(start) / length,
                                  right: left + piece.width * Double(end) / length, y: piece.y, h: piece.height))
            }
            // the tokens and where each starts in the piece
            var tokens: [(text: String, start: Int)] = []
            var current = "", currentStart = 0
            for (index, character) in text.enumerated() {
                if character == " " {
                    if !current.isEmpty { tokens.append((current, currentStart)); current = "" }
                } else {
                    if current.isEmpty { currentStart = index }
                    current.append(character)
                }
            }
            if !current.isEmpty { tokens.append((current, currentStart)) }
            var words: [String] = []
            var wordStart = 0, wordEnd = 0
            for token in tokens {
                let end = token.start + token.text.count
                if number(token.text) != nil || isDate(token.text) {
                    if !words.isEmpty { place(words.joined(separator: " "), wordStart, wordEnd); words = [] }
                    place(token.text, token.start, end)
                } else {
                    if words.isEmpty { wordStart = token.start }
                    words.append(token.text)
                    wordEnd = end
                }
            }
            if !words.isEmpty { place(words.joined(separator: " "), wordStart, wordEnd) }
            // where a piece held several cells, their edges are only estimates
            if cells.count - before > 1 { for index in before..<cells.count { cells[index].split = true } }
        }
        guard !cells.isEmpty else { return [] }
        // a tilted photo: straighten it first (by the slope of the text), or a wide row drifts onto the next one
        let slopes = pieces.filter { $0.width > $0.height * 3 && abs($0.angle) < 0.2 }.map(\.angle).sorted()
        if !slopes.isEmpty {
            let slope = tan(slopes[slopes.count / 2])
            for index in cells.indices { cells[index].y -= (cells[index].left + cells[index].right) / 2 * slope }
        }
        let lineHeight = cells.map(\.h).sorted()[cells.count / 2]
        // rows: cells whose middles are within about half a line of each other
        var rows: [[Cell]] = []
        for cell in cells.sorted(by: { $0.y < $1.y }) {
            if let last = rows.indices.last, let y = rows[last].first?.y, abs(cell.y - y) <= lineHeight * 0.55 {
                rows[last].append(cell)
            } else {
                rows.append([cell])
            }
        }
        // words a word's width apart are one cell ("AMOXICILLIN GREEN 500MG"): PDFs give every word on its own
        rows = rows.map { row in
            var joined: [Cell] = []
            for cell in row.sorted(by: { $0.left < $1.left }) {
                let isWords = number(cell.text) == nil && !isDate(cell.text)
                if isWords, let last = joined.last, number(last.text) == nil, !isDate(last.text),
                   cell.left - last.right < lineHeight * 0.8 {
                    joined[joined.count - 1].text += " " + cell.text
                    joined[joined.count - 1].right = max(last.right, cell.right)
                } else {
                    joined.append(cell)
                }
            }
            return joined
        }
        // columns: split where the page is blank all the way down the table (between the cells the reader found on
        // their own, whose edges are exact), so a wide name never runs columns together
        let numberRows = rows.filter { row in row.filter { number($0.text) != nil }.count >= 2 }
        let tableRows = numberRows.isEmpty ? rows.filter { $0.count >= 2 } : numberRows
        // cells split out of a joined piece have estimated edges: they count, but only around their middle
        let spans = tableRows.flatMap { $0 }.map { cell -> Cell in
            guard cell.split else { return cell }
            var narrow = cell
            let mid = (cell.left + cell.right) / 2, half = max(lineHeight * 0.3, (cell.right - cell.left) * 0.25)
            narrow.left = mid - half
            narrow.right = mid + half
            return narrow
        }
        var covered: [(left: Double, right: Double)] = []
        for cell in spans.sorted(by: { $0.left < $1.left }) {
            if let last = covered.indices.last, cell.left <= covered[last].right + lineHeight * 0.3 {
                covered[last].right = max(covered[last].right, cell.right)
            } else {
                covered.append((cell.left, cell.right))
            }
        }
        let bands = covered
        guard !bands.isEmpty else { return rows.map { $0.sorted { $0.left < $1.left }.map(\.text) } }
        return rows.map { row in
            var out = Array(repeating: "", count: bands.count)
            for cell in row.sorted(by: { $0.left < $1.left }) {
                let mid = (cell.left + cell.right) / 2
                // the column the cell's middle falls in, else the nearest
                let column = bands.firstIndex { $0.left - 1 <= mid && mid <= $0.right + 1 }
                    ?? bands.indices.min { abs((bands[$0].left + bands[$0].right) / 2 - mid) < abs((bands[$1].left + bands[$1].right) / 2 - mid) }!
                out[column] = out[column].isEmpty ? cell.text : out[column] + " " + cell.text
            }
            return out
        }
    }
}
