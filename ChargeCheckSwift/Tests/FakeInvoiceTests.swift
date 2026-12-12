import XCTest
import UIKit
import CoreImage
import ChargeCheckCore
@testable import ChargeCheck

/// Invoices the reader has never seen: made up at random (but the same every run), in five languages and many layouts,
/// drawn, roughed up like a phone photo, then read by the whole reader (Apple's real text and table readers, then the
/// invoice engine) and scored against what was really on them. The cloud log gets one line per invoice and a summary.
///
/// The number that matters most is "sure but wrong": a line the app would show as read correctly when it isn't.
final class FakeInvoiceTests: XCTestCase {
    // MARK: made-up invoices

    struct Line { var name: String; var qty: Double; var price: Double; var total: Double; var unit: Double; var extra: Double }
    struct Fake {
        var number: Int
        var language: String
        var style: NumberStyle
        var formula: TableFormula
        var columns: [Column]
        var lines: [Line]
        var total: Double
        var footer: [(String, Double)]
        var ruled: Bool
        var rightToLeft: Bool
        var tilt: Double
        var blur: Double
        var summary: String
    }
    enum NumberStyle: String { case english, european, plain, dinars, arabicDigits }
    enum Column: String, CaseIterable { case index, code, name, unitName, qty, price, extra, total, bonus, expiry, batch, company }

    /// A small fixed random generator, so every run makes the same invoices.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let products: [String: [String]] = [
        "en": ["Chicken breast 5kg", "Basmati rice 10kg", "Sunflower oil 5L", "Tomato paste 800g", "Mozzarella 2kg", "Paper cups 12oz",
               "Napkins x500", "Sugar 25kg", "Plain flour 16kg", "Tea bags x240", "Coffee beans 1kg", "Bin bags x100",
               "Washing up liquid 5L", "Chips 2.5kg", "Burger buns x48", "Mayonnaise 10L", "Ketchup 4.5kg", "Paracetamol 500mg x16",
               "Ibuprofen 200mg x24", "Amoxicillin 250mg", "Vitamin C 1000mg", "Omeprazole 20mg x28", "Hand gel 500ml", "Face masks x50"],
        "ar": ["رز بسمتي ١٠ كغم", "زيت دوار الشمس ٥ لتر", "سكر ٢٥ كغم", "طحين ١٦ كغم", "معجون طماطم", "شاي ليبتون", "حليب مجفف",
               "جبن أبيض", "مناديل ورقية", "معكرونة", "عدس أحمر", "باراسيتامول ٥٠٠"],
        "ckb": ["برنجی بەسمەتی", "ڕۆنی گوڵەبەڕۆژە", "شەکر ٢٥ کیلۆ", "ئارد ١٦ کیلۆ", "چای", "شیری وشک", "پەنیری سپی", "دەستەسڕ",
                "ماکەرۆنی", "نیسک"],
        "de": ["Hähnchenbrust 5kg", "Basmatireis 10kg", "Sonnenblumenöl 5L", "Tomatenmark 800g", "Mozzarella 2kg", "Pappbecher 300ml",
               "Servietten x500", "Zucker 25kg", "Weizenmehl 16kg", "Kaffeebohnen 1kg", "Müllbeutel x100", "Spülmittel 5L"],
        "fr": ["Blanc de poulet 5kg", "Riz basmati 10kg", "Huile de tournesol 5L", "Concentré de tomate", "Mozzarella 2kg",
               "Gobelets carton", "Serviettes x500", "Sucre 25kg", "Farine 16kg", "Café en grains 1kg", "Sacs poubelle x100",
               "Liquide vaisselle 5L"],
    ]

    static let headings: [String: [Column: String]] = [
        "en": [.index: "#", .code: "Code", .name: "Description", .unitName: "Unit", .qty: "Qty", .price: "Unit Price", .total: "Amount",
               .bonus: "Free", .expiry: "Expiry", .batch: "Batch", .company: "Brand"],
        "ar": [.index: "ت", .code: "الرمز", .name: "المادة", .unitName: "الوحدة", .qty: "الكمية", .price: "السعر", .total: "المبلغ",
               .bonus: "بونص", .expiry: "تاريخ الصلاحية", .batch: "رقم الدفعة", .company: "الشركة"],
        "ckb": [.index: "#", .code: "کۆد", .name: "کاڵا", .unitName: "یەکە", .qty: "بڕ", .price: "نرخ", .total: "کۆ",
                .bonus: "بێبەرامبەر", .expiry: "بەسەرچوون", .batch: "وەجبە", .company: "کۆمپانیا"],
        "de": [.index: "Pos", .code: "Art.-Nr.", .name: "Bezeichnung", .unitName: "Einheit", .qty: "Menge", .price: "Einzelpreis",
               .total: "Gesamt", .bonus: "Gratis", .expiry: "MHD", .batch: "Charge", .company: "Marke"],
        "fr": [.index: "N°", .code: "Réf.", .name: "Désignation", .unitName: "Unité", .qty: "Qté", .price: "Prix unitaire",
               .total: "Montant", .bonus: "Gratuit", .expiry: "DLUO", .batch: "Lot", .company: "Marque"],
    ]
    static let extraHeading: [TableFormula: [String: String]] = [
        .vatPercent: ["en": "VAT %", "ar": "الضريبة %", "ckb": "باج %", "de": "MwSt %", "fr": "TVA %"],
        .discountAmount: ["en": "Discount", "ar": "الخصم", "ckb": "داشکاندن", "de": "Rabatt", "fr": "Remise"],
        .discountPercent: ["en": "Disc %", "ar": "الخصم %", "ckb": "داشکاندن %", "de": "Rabatt %", "fr": "Remise %"],
    ]
    static let totalWord: [String: String] = ["en": "Total", "ar": "المجموع", "ckb": "کۆی گشتی", "de": "Gesamtbetrag", "fr": "Total TTC"]
    static let balanceWord: [String: String] = ["en": "Previous balance", "ar": "الرصيد السابق", "ckb": "باقی پێشوو", "de": "Saldo", "fr": "Solde"]

    static func make(_ number: Int) -> Fake {
        var rng = Seeded(state: UInt64(number) &* 7919 &+ 17)
        let language = ["en", "en", "ar", "ckb", "de", "fr", "en", "ar"][Int.random(in: 0..<8, using: &rng)]
        let style: NumberStyle
        switch language {
        case "de", "fr": style = Bool.random(using: &rng) ? .european : .plain
        case "ar", "ckb": style = [NumberStyle.dinars, .dinars, .arabicDigits, .english][Int.random(in: 0..<4, using: &rng)]
        default: style = [NumberStyle.english, .english, .plain, .dinars][Int.random(in: 0..<4, using: &rng)]
        }
        let formula: TableFormula = [TableFormula.plain, .plain, .plain, .vatPercent, .discountAmount, .discountPercent][Int.random(in: 0..<6, using: &rng)]
        // the columns: always name, qty, price, total; some extras; any order (Arabic and Kurdish drawn right to left)
        var columns: [Column] = [.name, .qty, .price, .total]
        if formula != .plain { columns.append(.extra) }
        for extra in [Column.index, .code, .unitName, .bonus, .expiry, .batch, .company] where Int.random(in: 0..<10, using: &rng) < 3 {
            columns.append(extra)
        }
        columns.shuffle(using: &rng)
        if Bool.random(using: &rng), let i = columns.firstIndex(of: .index) { columns.swapAt(0, i) }
        let names = (products[language] ?? products["en"]!).shuffled(using: &rng)
        let count = Int.random(in: 2...min(12, names.count), using: &rng)
        var lines: [Line] = []
        for k in 0..<count {
            let qty = Double(Int.random(in: 1...40, using: &rng))
            let price: Double = style == .dinars || style == .arabicDigits
                ? Double(Int.random(in: 1...200, using: &rng) * 250)
                : Double(Int.random(in: 50...9_000, using: &rng)) / 100
            var extra = 0.0
            var total = Money.round2(qty * price)
            switch formula {
            case .plain: break
            case .vatPercent:
                extra = [0, 5, 20, language == "de" ? 19 : 20, language == "fr" ? 5.5 : 0][Int.random(in: 0..<5, using: &rng)]
                total = Money.round2(qty * price * (1 + extra / 100))
            case .discountAmount:
                extra = Int.random(in: 0..<3, using: &rng) == 0 ? 0 : Money.round2(total * Double(Int.random(in: 1...15, using: &rng)) / 100)
                total = Money.round2(total - extra)
            case .discountPercent:
                extra = [0, 5, 10, 15][Int.random(in: 0..<4, using: &rng)]
                total = Money.round2(qty * price * (1 - extra / 100))
            }
            if style == .dinars || style == .arabicDigits { total = total.rounded() }
            let unit = formula == .discountAmount || formula == .discountPercent ? Money.round2(total / qty) : price
            lines.append(Line(name: names[k], qty: qty, price: price, total: total, unit: unit, extra: extra))
        }
        let total = Money.round2(lines.reduce(0) { $0 + $1.total })
        var footer: [(String, Double)] = [(totalWord[language] ?? "Total", total)]
        if Bool.random(using: &rng) {
            let before = Double(Int.random(in: 10...900, using: &rng)) * (style == .dinars ? 10_000 : 10)
            footer.append((balanceWord[language] ?? "Balance", before))
            footer.append(("=", Money.round2(before + total)))
        }
        let ruled = Int.random(in: 0..<10, using: &rng) < 7
        let tilt = Double(Int.random(in: -15...15, using: &rng)) / 10
        let blur = Double(Int.random(in: 0...12, using: &rng)) / 10
        let summary = "\(language) \(style.rawValue) \(formula.rawValue) \(columns.map(\.rawValue).joined(separator: ",")) \(ruled ? "ruled" : "unruled") tilt \(tilt)° blur \(blur)"
        return Fake(number: number, language: language, style: style, formula: formula, columns: columns, lines: lines, total: total,
                    footer: footer, ruled: ruled, rightToLeft: language == "ar" || language == "ckb", tilt: tilt, blur: blur, summary: summary)
    }

    // MARK: printing a number the way that invoice does

    static func format(_ value: Double, _ style: NumberStyle, decimals: Int = 2) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = style != .plain
        f.minimumFractionDigits = (style == .dinars || style == .arabicDigits) && value == value.rounded() ? 0 : decimals
        f.maximumFractionDigits = decimals
        switch style {
        case .english, .dinars, .plain:
            f.groupingSeparator = ","
            f.decimalSeparator = "."
        case .european:
            f.groupingSeparator = "."
            f.decimalSeparator = ","
        case .arabicDigits:
            f.groupingSeparator = "٬"
            f.decimalSeparator = "٫"
        }
        var text = f.string(from: NSNumber(value: value)) ?? "\(value)"
        if style == .arabicDigits {
            text = String(text.map { c -> Character in
                guard let d = c.wholeNumberValue, c.isASCII else { return c }
                return Character(UnicodeScalar(0x0660 + d)!)
            })
        }
        return text
    }

    static func cell(_ column: Column, _ line: Line, _ index: Int, _ fake: Fake) -> String {
        switch column {
        case .index: return "\(index + 1)"
        case .code: return "P\(1000 + (line.name.count * 37 + index * 11) % 9000)"
        case .name: return line.name
        case .unitName: return ["PCS", "BOX", "KG", "CTN"][index % 4]
        case .qty: return format(line.qty, fake.style == .arabicDigits ? .arabicDigits : .plain, decimals: 0)
        case .price: return format(line.price, fake.style)
        case .extra:
            if fake.formula == .discountAmount { return format(line.extra, fake.style) }
            return format(line.extra, fake.style == .arabicDigits ? .arabicDigits : .plain, decimals: line.extra == line.extra.rounded() ? 0 : 1)
        case .total: return format(line.total, fake.style)
        case .bonus: return index % 3 == 0 ? "1" : "0"
        case .expiry: return "20\(27 + index % 3)-0\(1 + index % 9)-01"
        case .batch: return ["SX818", "250912", "B7731", "LT0042"][index % 4]
        case .company: return ["ACME", "NOVA", "ALPHA", "ZEN"][index % 4]
        }
    }

    // MARK: drawing it like a photo

    static func draw(_ fake: Fake) -> UIImage {
        let widths: [Column: CGFloat] = [.index: 60, .code: 120, .name: 420, .unitName: 90, .qty: 100, .price: 170, .extra: 130, .total: 190,
                                         .bonus: 90, .expiry: 170, .batch: 130, .company: 130]
        let order: [Column] = fake.rightToLeft ? Array(fake.columns.reversed()) : fake.columns
        let tableWidth = order.reduce(CGFloat(0)) { $0 + (widths[$1] ?? 120) }
        let pageWidth = max(1400, tableWidth + 120)
        let rowHeight: CGFloat = 62
        let height = 300 + CGFloat(fake.lines.count + 1) * rowHeight + CGFloat(fake.footer.count) * 62 + 160
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let clean = UIGraphicsImageRenderer(size: CGSize(width: pageWidth, height: height), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: pageWidth, height: height))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = fake.rightToLeft ? .right : .left
            let font = UIFont.systemFont(ofSize: 25)
            let bold = UIFont.boldSystemFont(ofSize: 25)
            ("SAMPLE TRADING CO.  #\(4000 + fake.number)" as NSString).draw(at: CGPoint(x: 60, y: 50), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 34)])
            var y: CGFloat = 200
            let left = (pageWidth - tableWidth) / 2
            let heads = headings[fake.language] ?? headings["en"]!
            let all: [[String]] = [order.map { $0 == .extra ? (extraHeading[fake.formula]?[fake.language] ?? "") : (heads[$0] ?? "") }]
                + fake.lines.enumerated().map { index, line in order.map { cell($0, line, index, fake) } }
            for (r, row) in all.enumerated() {
                var x = left
                for (c, text) in row.enumerated() {
                    let w = widths[order[c]] ?? 120
                    let rect = CGRect(x: x, y: y, width: w, height: rowHeight)
                    if fake.ruled {
                        UIColor.darkGray.setStroke()
                        context.stroke(rect)
                    }
                    (text as NSString).draw(in: rect.insetBy(dx: 8, dy: 15),
                                            withAttributes: [.font: r == 0 ? bold : font, .foregroundColor: UIColor.black, .paragraphStyle: paragraph])
                    x += w
                }
                y += rowHeight
            }
            y += 30
            for (label, amount) in fake.footer {
                let text = "\(label)  \(Self.format(amount, fake.style))"
                let rect = CGRect(x: fake.rightToLeft ? left : left + tableWidth - 520, y: y, width: 520, height: 50)
                (text as NSString).draw(in: rect, withAttributes: [.font: bold, .foregroundColor: UIColor.black, .paragraphStyle: paragraph])
                y += 62
            }
        }
        // like a phone photo: a little tilted, a little soft, compressed
        guard var image = CIImage(image: clean) else { return clean }
        let extent = image.extent
        image = image.transformed(by: CGAffineTransform(translationX: -extent.midX, y: -extent.midY)
            .concatenating(CGAffineTransform(rotationAngle: fake.tilt * .pi / 180))
            .concatenating(CGAffineTransform(translationX: extent.midX, y: extent.midY)))
        image = image.composited(over: CIImage(color: .white).cropped(to: extent)).cropped(to: extent)
        if fake.blur > 0 { image = image.clampedToExtent().applyingGaussianBlur(sigma: fake.blur).cropped(to: extent) }
        let context = CIContext()
        guard let cg = context.createCGImage(image, from: extent),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.55), let photo = UIImage(data: jpeg) else { return clean }
        return photo
    }

    // MARK: reading and scoring

    struct Score { var lines = 0, right = 0, sureButWrong = 0, totalRight = 0, invoices = 0, allRight = 0 }

    func testInvoicesNeverSeenBefore() async throws {
        var score = Score()
        var byLanguage: [String: Score] = [:]
        let savedLanguage = UserDefaults.standard.string(forKey: Regional.languageKey)
        defer {
            UserDefaults.standard.set(savedLanguage, forKey: Regional.languageKey)
            Regional.apply()
        }
        // 1–90: the invoices the engine was tuned on; 91–150: fresh ones, never looked at before they were read
        for number in 1...150 {
            let fake = Self.make(number)
            // the reader set to the invoice's language, as the shop would set it
            UserDefaults.standard.set(fake.language, forKey: Regional.languageKey)
            Regional.apply()
            let photo = Self.draw(fake)
            let outcome = await InvoiceReader.read(pages: [photo], book: PriceBook([], shop: ""), knownSuppliers: [],
                                                   doubleCheck: true, progress: { _ in })
            var unused = fake.lines
            var right = 0, sureButWrong = 0
            for line in outcome.invoice.lines {
                if let i = unused.firstIndex(where: { abs($0.qty - line.qty) < 0.001 && abs($0.unit - line.unit) <= 0.011 }) {
                    unused.remove(at: i)
                    right += 1
                } else if line.reads == 2 && line.warn.isEmpty && !line.disagree {
                    sureButWrong += 1
                }
            }
            let totalRight = outcome.invoice.printedTotal.map { abs($0 - fake.total) <= 0.011 } ?? false
            let perfect = right == fake.lines.count && outcome.invoice.lines.count == fake.lines.count && totalRight
            for key in ["all", fake.language, number <= 90 ? "tuned 1-90" : "fresh 91-150"] {
                var s = key == "all" ? score : (byLanguage[key] ?? Score())
                s.invoices += 1
                s.lines += fake.lines.count
                s.right += right
                s.sureButWrong += sureButWrong
                s.totalRight += totalRight ? 1 : 0
                s.allRight += perfect ? 1 : 0
                if key == "all" { score = s } else { byLanguage[key] = s }
            }
            let read = outcome.invoice.lines.map { "\(Self.format($0.qty, .plain, decimals: 2))×\(Self.format($0.unit, .plain))\($0.reads == 2 && $0.warn.isEmpty ? "" : "?")" }
            if !perfect {
                print("FAKE \(number) decision: \(InvoiceReader.lastDecision)")
                // what each step saw, to see why
                let page = photo.prepared()
                for (index, table) in (await InvoiceReader.tableGrids([page]).first ?? []).enumerated() {
                    print("FAKE \(number) table \(index): " + table.map { $0.joined(separator: " | ") }.joined(separator: " // "))
                    let r = TableEngine.read(table)
                    print("FAKE \(number) table \(index) reading: " + (r.map { "verified \($0.verified)/\($0.lines.count) \($0.columns)" } ?? "none"))
                }
                if let picture = page.cgImage {
                    let grid = TableEngine.grid(from: InvoiceReader.pieces(in: picture, words: [], correct: true))
                    print("FAKE \(number) grid: " + grid.map { $0.joined(separator: " | ") }.joined(separator: " // "))
                    let r = TableEngine.read(grid)
                    print("FAKE \(number) grid reading: " + (r.map { "verified \($0.verified)/\($0.lines.count) \($0.columns)" } ?? "none"))
                }
            }
            print("FAKE \(number) [\(fake.summary)] lines \(right)/\(fake.lines.count) (read \(outcome.invoice.lines.count)) total \(totalRight ? "right" : "WRONG \(outcome.invoice.printedTotal.map { "\($0)" } ?? "none") vs \(fake.total)") sure-but-wrong \(sureButWrong)\(perfect ? " PERFECT" : "") :: " + read.joined(separator: " "))
        }
        func line(_ name: String, _ s: Score) -> String {
            "\(name): \(s.allRight)/\(s.invoices) invoices perfect, lines \(s.right)/\(s.lines) (\(s.lines == 0 ? 0 : s.right * 100 / s.lines)%), totals \(s.totalRight)/\(s.invoices), sure-but-wrong lines \(s.sureButWrong)"
        }
        print("FAKE SUMMARY " + line("all", score))
        for (language, s) in byLanguage.sorted(by: { $0.key < $1.key }) { print("FAKE SUMMARY " + line(language, s)) }
        // the promise: a line shown as right is right
        XCTAssertEqual(score.sureButWrong, 0, "lines shown as read correctly that weren't")
    }
}
