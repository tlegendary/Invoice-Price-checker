import XCTest
import UIKit
import ChargeCheckCore
@testable import ChargeCheck

/// The whole invoice reader on pictures of invoices: Apple's real text reader (and table reader) on the simulator, then
/// the invoice engine. The invoices are drawn here (made-up suppliers, no phone numbers), in layouts that tripped the
/// old reader: many columns after the prices, balances under the total, any column order, no table lines.
final class InvoiceEngineImageTests: XCTestCase {
    /// Draws a table invoice: optional title lines, a ruled (or unruled) table, amounts under it.
    private func draw(title: [String], header: [String], rows: [[String]], widths: [CGFloat], footer: [String], ruled: Bool = true) -> UIImage {
        let pageWidth: CGFloat = 1700
        let rowHeight: CGFloat = 64
        let height = 260 + CGFloat(rows.count + 1) * rowHeight + CGFloat(footer.count) * 60 + 200
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: pageWidth, height: height), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: pageWidth, height: height))
            let font = UIFont.systemFont(ofSize: 26)
            let bold = UIFont.boldSystemFont(ofSize: 26)
            var y: CGFloat = 40
            for line in title {
                (line as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor.black])
                y += 50
            }
            y = max(y + 40, 220)
            let left: CGFloat = 40
            let all = [header] + rows
            for (r, row) in all.enumerated() {
                var x = left
                for (c, text) in row.enumerated() where c < widths.count {
                    let rect = CGRect(x: x, y: y, width: widths[c], height: rowHeight)
                    if ruled {
                        UIColor.black.setStroke()
                        context.stroke(rect)
                    }
                    let attributes: [NSAttributedString.Key: Any] = [.font: r == 0 ? bold : font, .foregroundColor: UIColor.black]
                    (text as NSString).draw(in: rect.insetBy(dx: 8, dy: 16), withAttributes: attributes)
                    x += widths[c]
                }
                y += rowHeight
            }
            y += 30
            let totalsX = left + widths.prefix(4).reduce(0, +)
            for amount in footer {
                let rect = CGRect(x: totalsX, y: y, width: 300, height: 52)
                if ruled { context.stroke(rect) }
                (amount as NSString).draw(in: rect.insetBy(dx: 10, dy: 12), withAttributes: [.font: bold, .foregroundColor: UIColor.black])
                y += 60
            }
        }
    }

    private func read(_ image: UIImage) async -> ReadOutcome {
        await InvoiceReader.read(pages: [image], book: PriceBook([], shop: ""), knownSuppliers: [], doubleCheck: true, progress: { _ in })
    }

    /// What each step saw (in the cloud log): Apple's text pieces, the rows and columns rebuilt from them, Apple's table
    /// reader's tables, and what the engine made of each.
    private func diagnose(_ name: String, _ image: UIImage) async {
        guard let picture = image.prepared().cgImage else { return }
        let pieces = InvoiceReader.pieces(in: picture, words: [], correct: true)
        print("ENGINE \(name) pieces: " + pieces.prefix(60).map { "[\($0.text) x\(Int($0.x)) y\(Int($0.y)) w\(Int($0.width)) h\(Int($0.height))]" }.joined(separator: " "))
        let grid = TableEngine.grid(from: pieces)
        print("ENGINE \(name) grid: " + grid.map { $0.joined(separator: " | ") }.joined(separator: " // "))
        if let reading = TableEngine.read(grid) {
            print("ENGINE \(name) grid reading: verified \(reading.verified)/\(reading.lines.count) cols \(reading.columns) total \(reading.linesTotal) stated \(reading.statedTotal.map { "\($0)" } ?? "none")")
        } else {
            print("ENGINE \(name) grid reading: none")
        }
        let tables = await InvoiceReader.tableGrids([image.prepared()])
        for (index, table) in (tables.first ?? []).enumerated() {
            print("ENGINE \(name) table \(index): " + table.map { $0.joined(separator: " | ") }.joined(separator: " // "))
            if let reading = TableEngine.read(table) {
                print("ENGINE \(name) table \(index) reading: verified \(reading.verified)/\(reading.lines.count) cols \(reading.columns)")
            }
        }
        if tables.first?.isEmpty ?? true { print("ENGINE \(name) tables: none") }
    }

    private func report(_ name: String, _ outcome: ReadOutcome) {
        let lines = outcome.invoice.lines.map { "\($0.qty)×\($0.unit) \($0.desc)" }.joined(separator: " | ")
        print("ENGINE \(name): \(outcome.invoice.lines.count) lines, total \(outcome.invoice.printedTotal.map { "\($0)" } ?? "none"): \(lines)")
    }

    func testAPharmacyInvoiceWithTenColumnsAndBalances() async {
        let header = ["#", "Item Name", "Quantity", "Price", "Line Total", "Bouns", "Expiry", "Batch", "Form", "Company"]
        let rows = [
            ["1", "NEXIUM 14TAB 20MG", "18", "9,800.00", "176,400.00", "0", "2027-11-01", "SX818", "TABLET", "ASTRAZENECA"],
            ["2", "AMOXICILLIN GREEN 500MG", "5", "6,180.00", "30,900.00", "0", "2028-09-01", "250912", "VIAL", "LEAN"],
            ["3", "BRONQUIM ELIXER", "6", "4,441.50", "26,649.00", "0", "2028-10-01", "133", "SYRUP", "FERRER"],
            ["4", "EUTHYROX 25 MG", "6", "4,394.25", "26,365.50", "0", "2027-12-01", "G02MR8", "TABLET", "MERCK"],
            ["5", "MENASTEP ENEMA 100ML", "6", "2,500.00", "15,000.00", "0", "2029-12-01", "3640", "LUBRICANT", "TURKEY"],
            ["6", "ENEMA SALINE LAXATIVE", "4", "2,950.00", "11,800.00", "0", "3030-01-01", "3651", "LUBRICANT", "TURKEY"],
            ["7", "ROMPIRIN E 100MG", "5", "2,100.00", "10,500.00", "0", "2029-05-01", "T0200241", "TABLET", "ANTIBIOTIC"],
            ["8", "METZOLE-500MG", "5", "3,850.00", "19,250.00", "0", "2028-06-01", "PZMTE001", "TABLET", "AQUALAB"],
            ["9", "CORN REMOVAL PLASTER", "3", "847.00", "2,541.00", "0", "2028-01-01", "0", "MEDICAL", "PRC"],
            ["10", "PARADOL 125MG", "5", "1,211.70", "6,058.50", "1", "2027-09-01", "24247", "SUPP", "ALGADEED"],
        ]
        let image = draw(title: ["SAMPLE DRUG STORE", "Invoice 6259   2026-12-08"], header: header, rows: rows,
                         widths: [50, 330, 110, 150, 170, 80, 160, 140, 160, 200],
                         footer: ["325,464.00", "0.00", "17,760,756.55", "18,086,220.55"])
        await diagnose("pharmacy", image)
        let outcome = await read(image)
        report("pharmacy", outcome)
        XCTAssertEqual(outcome.invoice.lines.count, 10)
        XCTAssertEqual(outcome.invoice.lines.map(\.qty), [18, 5, 6, 6, 6, 4, 5, 5, 3, 5])
        XCTAssertEqual(outcome.invoice.lines.map(\.unit), [9800, 6180, 4441.5, 4394.25, 2500, 2950, 2100, 3850, 847, 1211.7])
        XCTAssertEqual(outcome.invoice.printedTotal, 325_464, "the total, not a balance")
        XCTAssertEqual(outcome.invoice.lines.last?.desc, "PARADOL 125MG")
    }

    func testAUKInvoiceWithVATAndOtherColumns() async {
        let header = ["Code", "Description", "Qty", "Unit Price", "VAT %", "Amount"]
        let rows = [
            ["A102", "Chicken breast fillets 5kg", "4", "21.50", "0", "86.00"],
            ["B220", "Rapeseed oil 20L", "2", "32.99", "0", "65.98"],
            ["C310", "Paper napkins x500", "6", "3.25", "20", "23.40"],
            ["D004", "Mayonnaise 10L", "1", "18.75", "0", "18.75"],
        ]
        let image = draw(title: ["SAMPLE FOODS LTD", "Invoice INV-20431"], header: header, rows: rows,
                         widths: [110, 470, 90, 170, 110, 170], footer: ["194.13"])
        await diagnose("uk", image)
        let outcome = await read(image)
        report("uk", outcome)
        XCTAssertEqual(outcome.invoice.lines.count, 4)
        XCTAssertEqual(outcome.invoice.lines.map(\.qty), [4, 2, 6, 1])
        XCTAssertEqual(outcome.invoice.lines.map(\.unit), [21.5, 32.99, 3.25, 18.75])
    }

    func testColumnsInAnotherOrderWithoutTableLines() async {
        let header = ["Total", "Price", "Item", "Qty"]
        let rows = [
            ["12,000", "4,000", "Basmati rice 5kg", "3"],
            ["7,500", "2,500", "Sunflower oil 1L", "3"],
            ["36,000", "18,000", "Sugar 50kg", "2"],
        ]
        let image = draw(title: ["SAMPLE WHOLESALE"], header: header, rows: rows, widths: [190, 190, 440, 110],
                         footer: ["55,500"], ruled: false)
        let outcome = await read(image)
        report("reordered", outcome)
        XCTAssertEqual(outcome.invoice.lines.map(\.qty), [3, 3, 2])
        XCTAssertEqual(outcome.invoice.lines.map(\.unit), [4000, 2500, 18000])
    }
}
