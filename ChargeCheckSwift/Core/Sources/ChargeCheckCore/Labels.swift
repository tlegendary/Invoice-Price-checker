import Foundation

/// A sheet of sticky labels (A4), how many across and down, and the gaps.
public struct LabelSheet: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var columns: Int
    public var rows: Int
    /// Page margins and gaps between labels, in points (1/72 inch).
    public var top: Double, left: Double, gapX: Double, gapY: Double

    public static let a4Width = 595.0, a4Height = 842.0

    /// Common A4 sheets: 21 (3 × 7), 24 (3 × 8) and 65 (5 × 13) labels.
    public static let common: [LabelSheet] = [
        LabelSheet(name: "21 per sheet (3 × 7)", columns: 3, rows: 7, top: 43, left: 20, gapX: 7, gapY: 0),
        LabelSheet(name: "24 per sheet (3 × 8)", columns: 3, rows: 8, top: 37, left: 20, gapX: 7, gapY: 0),
        LabelSheet(name: "65 per sheet (5 × 13)", columns: 5, rows: 13, top: 30, left: 13, gapX: 7, gapY: 0)
    ]

    public var perPage: Int { columns * rows }
    public var labelWidth: Double { (Self.a4Width - left * 2 - gapX * Double(columns - 1)) / Double(columns) }
    public var labelHeight: Double { (Self.a4Height - top * 2 - gapY * Double(rows - 1)) / Double(rows) }

    /// Where the n-th label goes: page, and its top-left corner on that page.
    public func place(_ index: Int) -> (page: Int, x: Double, y: Double) {
        let page = index / perPage
        let onPage = index % perPage
        let row = onPage / columns, column = onPage % columns
        return (page, left + Double(column) * (labelWidth + gapX), top + Double(row) * (labelHeight + gapY))
    }

    public func pages(for count: Int) -> Int { count <= 0 ? 0 : (count + perPage - 1) / perPage }
}

/// One label to print: what it says and which barcode it carries.
public struct ShelfLabel: Equatable, Sendable {
    public var name: String
    public var price: String
    public var barcode: String?

    public init(name: String, price: String, barcode: String?) {
        self.name = name
        self.price = price
        self.barcode = barcode
    }
}

public enum Labels {
    /// One label per copy, in order.
    public static func expand(_ items: [(label: ShelfLabel, copies: Int)]) -> [ShelfLabel] {
        items.flatMap { Array(repeating: $0.label, count: max(0, $0.copies)) }
    }

    /// True for a valid EAN-13 or EAN-8 (check digit correct). Other codes are printed as Code 128.
    public static func isEAN(_ code: String) -> Bool {
        let digits = code.compactMap(\.wholeNumberValue)
        guard digits.count == code.count, digits.count == 13 || digits.count == 8 else { return false }
        let body = digits.dropLast()
        var sum = 0
        for (i, d) in body.reversed().enumerated() { sum += d * (i % 2 == 0 ? 3 : 1) }
        return (10 - sum % 10) % 10 == digits.last
    }

    /// What can be printed as a barcode: digits and plain ASCII letters (Code 128), at most 40 characters.
    public static func printable(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespaces), !code.isEmpty, code.count <= 40,
              code.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else { return nil }
        return code
    }
}
