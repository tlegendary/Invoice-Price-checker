import XCTest
@testable import ChargeCheckCore

final class TableEngineTests: XCTestCase {
    /// A Kurdistan drug-store invoice laid out like a real one (10 columns: #, name, qty, price, line total, bonus,
    /// expiry, batch, form, company; headings partly in Arabic; dinars; previous and new balance printed under the total).
    private let pharmacy: [[String]] = [
        ["#", "Item Name", "Quantity", "Price", "السعر الاجمالي", "Bouns", "تاريخ الصلاحية", "رقم الدفعة", "التصنيف", "الشركة"],
        ["1", "NEXIUM 14TAB 20MG", "18", "9,800.00", "176,400.00", "0", "2027-11-01", "SX818", "TABLET", "ASTRAZENECA"],
        ["2", "AMOXICILLIN GREEN 500MG", "5", "6,180.00", "30,900.00", "0", "2028-09-01", "250912", "VIAL", "LEAN"],
        ["3", "BRONQUIM ELIXER", "6", "4,441.50", "26,649.00", "0", "2028-10-01", "133", "SYRUP", "FERRER-ASPAN"],
        ["4", "EUTHYROX 25 MG", "6", "4,394.25", "26,365.50", "0", "2027-12-01", "G02MR8", "TABLET", "MERCK SERON"],
        ["5", "MENASTEP ENEMA 100ML", "6", "2,500.00", "15,000.00", "0", "2029-12-01", "3640", "LUBRICANT", "TURKEY"],
        ["6", "ENEMA SALINE LAXATIVE", "4", "2,950.00", "11,800.00", "0", "3030-01-01", "3651", "LUBRICANT", "TURKEY"],
        ["7", "ROMPIRIN E 100MG", "5", "2,100.00", "10,500.00", "0", "2029-05-01", "T0200241", "TABLET", "ANTIBIOTIC"],
        ["8", "METZOLE-500MG", "5", "3,850.00", "19,250.00", "0", "2028-06-01", "PZMTE001", "TABLET", "AQUALAB"],
        ["9", "CORN REMOVAL PLASTER/6PCS", "3", "847.00", "2,541.00", "0", "2028-01-01", "0", "MEDICAL-INS", "PRC"],
        ["10", "PARADOL 125MG", "5", "1,211.70", "6,058.50", "1", "2027-09-01", "24247", "SUPP", "AL-GADEED"],
        ["", "", "", "", "325,464.00"],
        ["", "", "", "", "0.00"],
        ["", "", "", "", "17,760,756.55"],
        ["", "", "", "", "18,086,220.55"],
    ]

    func testAKurdishPharmacyInvoiceWithTenColumnsAndBalances() throws {
        let reading = try XCTUnwrap(TableEngine.read(pharmacy))
        XCTAssertEqual(reading.lines.count, 10)
        XCTAssertEqual(reading.verified, 10, "every line's quantity × price is its printed total")
        XCTAssertEqual(reading.columns.qty, 2)
        XCTAssertEqual(reading.columns.price, 3)
        XCTAssertEqual(reading.columns.total, 4)
        XCTAssertEqual(reading.columns.name, 1)
        XCTAssertEqual(reading.columns.bonus, 5)
        XCTAssertEqual(reading.lines[0].qty, 18)
        XCTAssertEqual(reading.lines[0].unit, 9800)
        XCTAssertEqual(reading.lines[3].unit, 4394.25)
        XCTAssertEqual(reading.lines[9].qty, 5, "the free one isn't counted as bought")
        XCTAssertEqual(reading.free["PARADOL 125MG"], 1)
        XCTAssertEqual(reading.lines[9].desc, "PARADOL 125MG", "the strength is part of the product")
        XCTAssertEqual(reading.linesTotal, 325_464, accuracy: 0.001)
        XCTAssertEqual(reading.statedTotal, 325_464, "the total, never the previous or new balance printed under it")
        XCTAssertTrue(reading.addsUp)
        XCTAssertTrue(reading.lines.allSatisfy { $0.reads == 2 && $0.warn.isEmpty })
    }

    func testAnyColumnOrderWithoutHeadings() throws {
        // line total first, then price, name, code, quantity
        let rows = [
            ["12.50", "2.50", "Tomatoes 6kg", "A12", "5"],
            ["30.00", "7.50", "Olive oil 1L", "B07", "4"],
            ["9.99", "9.99", "Flour 16kg", "C99", "1"],
            ["Total 52.49"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows, printedAmounts: [52.49]))
        XCTAssertEqual(reading.columns.qty, 4)
        XCTAssertEqual(reading.columns.price, 1)
        XCTAssertEqual(reading.columns.total, 0)
        XCTAssertEqual(reading.lines.map(\.qty), [5, 4, 1])
        XCTAssertTrue(reading.lines[0].raw.hasPrefix("Tomatoes"))
        XCTAssertTrue(reading.addsUp)
    }

    func testArabicHeadingsAndArabicDigits() throws {
        let rows = [
            ["المجموع", "السعر", "الكمية", "المادة"],
            ["١٢٠٠٠", "٤٠٠٠", "٣", "رز بسمتي"],
            ["٧٥٠٠", "٢٥٠٠", "٣", "زيت دوار الشمس"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows, printedAmounts: [19_500]))
        XCTAssertEqual(reading.columns.name, 3)
        XCTAssertEqual(reading.lines.map(\.unit), [4000, 2500])
        XCTAssertEqual(reading.lines.map(\.qty), [3, 3])
        XCTAssertEqual(reading.statedTotal, 19_500)
    }

    func testGermanDecimalCommas() throws {
        let rows = [
            ["Artikel", "Menge", "Einzelpreis", "Gesamt"],
            ["Milch 1L", "12", "0,89", "10,68"],
            ["Butter 250g", "10", "2,19", "21,90"],
            ["Käse", "3", "1.234,50", "3.703,50"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.verified, 3)
        XCTAssertEqual(reading.lines.map(\.unit), [0.89, 2.19, 1234.5])
    }

    func testLineTotalsWithVAT() throws {
        let rows = [
            ["Description", "Qty", "Unit", "VAT %", "Amount"],
            ["Paper towels", "2", "10.00", "20", "24.00"],
            ["Coffee beans", "1", "15.00", "20", "18.00"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.columns.formula, .vatPercent)
        XCTAssertEqual(reading.lines.map(\.unit), [10, 15], "the price before VAT")
        XCTAssertEqual(reading.lines.map(\.vat), [20, 20])
        XCTAssertEqual(reading.verified, 2)
    }

    func testVATColumnWithZeroRatedLines() throws {
        let rows = [
            ["Code", "Description", "Qty", "Unit Price", "VAT %", "Amount"],
            ["A102", "Chicken breast fillets 5kg", "4", "21.50", "0", "86.00"],
            ["B220", "Rapeseed oil 20L", "2", "32.99", "0", "65.98"],
            ["C310", "Paper napkins x500", "6", "3.25", "20", "23.40"],
            ["D004", "Mayonnaise 10L", "1", "18.75", "0", "18.75"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows, printedAmounts: [194.13]))
        XCTAssertEqual(reading.columns.formula, .vatPercent)
        XCTAssertEqual(reading.verified, 4)
        XCTAssertEqual(reading.lines.map(\.vat), [0, 0, 20, 0])
        XCTAssertEqual(reading.statedTotal, 194.13)
    }

    func testLinesWithADiscountAmount() throws {
        let rows = [
            ["Item", "Qty", "Price", "Disc", "Total"],
            ["Rice 10kg", "4", "12.00", "4.00", "44.00"],
            ["Sugar 5kg", "2", "5.00", "1.00", "9.00"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.columns.formula, .discountAmount)
        XCTAssertEqual(reading.lines.map(\.unit), [11, 4.5], "what each one really cost after the discount")
    }

    func testAMisreadLineIsMarkedToCheckNeverTrusted() throws {
        var rows = pharmacy
        rows[3][4] = "26,849.00"   // the reader saw a 6 as an 8
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.verified, 9)
        XCTAssertEqual(reading.lines[2].reads, 1)
        XCTAssertFalse(reading.lines[2].warn.isEmpty)
        XCTAssertFalse(reading.addsUp, "doesn't add up: the invoice isn't treated as checked")
        XCTAssertNil(reading.statedTotal)
    }

    func testANameOnTwoRows() throws {
        let rows = [
            ["Item", "Qty", "Price", "Total"],
            ["Amoxicillin green", "5", "6,180.00", "30,900.00"],
            ["500mg", "", "", ""],
            ["Paradol", "5", "1,211.70", "6,058.50"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.lines.count, 2)
        XCTAssertTrue(reading.lines[0].raw.hasSuffix("500mg"))
    }

    func testCellsTheReaderMissed() throws {
        // what Apple's reader really gave for drawn invoices: a lone "5" and "1" missed, "4,394.25" read as "4.394.25"
        var rows = pharmacy
        rows[2][2] = ""
        rows[4][3] = "4.394.25"
        rows[1][0] = ""
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.verified, 10)
        XCTAssertEqual(reading.lines[1].qty, 5, "total ÷ price, a whole number")
        XCTAssertEqual(reading.lines[3].unit, 4394.25)
        XCTAssertTrue(reading.addsUp)
        let uk = [
            ["Code", "Description", "Qty", "Unit Price", "VAT %", "Amount"],
            ["A102", "Chicken breast fillets 5kg", "4", "21.50", "", "86.00"],
            ["B220", "Rapeseed oil 20L", "2", "32.99", "", "65.98"],
            ["C310", "Paper napkins x500", "6", "3.25", "20", "23.40"],
            ["D004", "Mayonnaise 10L", "", "18.75", "", "18.75"],
        ]
        let vat = try XCTUnwrap(TableEngine.read(uk, printedAmounts: [194.13]))
        XCTAssertEqual(vat.columns.formula, .vatPercent)
        XCTAssertEqual(vat.verified, 4)
        XCTAssertEqual(vat.lines.map(\.qty), [4, 2, 6, 1])
        XCTAssertTrue(vat.addsUp)
        // a quantity that isn't a whole number from total ÷ price is never made up
        XCTAssertNil(TableEngine.inferredQty(p: 3.0, t: 10.0, extra: nil, formula: .plain))
    }

    func testAMissedDiscountPercentIsWorkedOutOnlyWhenRound() throws {
        let rows = [
            ["Description", "Disc %", "Qty", "Unit Price", "Amount"],
            ["Vitamin C 1000mg", "5", "33", "32.42", "1,016.37"],
            ["Mayonnaise 10L", "15", "35", "20.76", "617.61"],
            ["Sunflower oil 5L", "", "25", "37.31", "886.11"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.columns.formula, .discountPercent)
        XCTAssertEqual(reading.verified, 3, "886.11 = 25 × 37.31 less 5%")
        XCTAssertEqual(TableEngine.inferredPercent(q: 25, p: 37.31, t: 886.11, formula: .discountPercent), 5)
        XCTAssertNil(TableEngine.inferredPercent(q: 25, p: 37.31, t: 871.4, formula: .discountPercent), "6.58%: a misread, not a rate")
    }

    func testArabicDigitSeparatorsMixedUp() {
        XCTAssertEqual(TableEngine.number("١,٣٤٩٫٠٠٠"), 1_349_000, "٫ before three digits is a thousands mark")
        XCTAssertEqual(TableEngine.number("٣٬٧٨٤٫٥٩٠"), 3_784_590)
        XCTAssertEqual(TableEngine.number("٢٢,٥٢٢٫٥٠"), 22_522.5, "two digits after it: a decimal")
    }

    func testADiscountIsNeverTakenForTheTotal() throws {
        // swapping the discount and total columns also satisfies qty × price − discount = total
        let rows = [
            ["Discount", "Item", "Price", "Amount", "Qty"],
            ["250,600", "Tomato paste", "44,750", "1,539,400", "40"],
            ["91,740", "Paracetamol", "34,750", "742,260", "24"],
            ["29,250", "Rice", "37,500", "1,433,250", "39"],
        ]
        let reading = try XCTUnwrap(TableEngine.read(rows, printedAmounts: [3_714_910]))
        XCTAssertEqual(reading.columns.total, 3)
        XCTAssertEqual(reading.columns.extra, 0)
        XCTAssertTrue(reading.addsUp)
    }

    func testATiltedPhotoKeepsItsRows() throws {
        // a 1.5° tilt across a wide table: the right end of a row sits lower than the next row's left end
        let slope = tan(1.5 * Double.pi / 180)
        func piece(_ text: String, _ x: Double, _ row: Double) -> TextPiece {
            TextPiece(text: text, confidence: 1, x: x, y: 100 + row * 40 + x * slope, width: Double(text.count) * 14, height: 20,
                      angle: atan(slope))
        }
        var pieces: [TextPiece] = []
        for (row, values) in [["Description Long", "Qty", "Price", "Total"], ["Sugar twenty five", "3", "4,000", "12,000"],
                              ["Basmati rice ten kg", "2", "18,000", "36,000"], ["Sunflower oil five", "5", "2,500", "12,500"]].enumerated() {
            for (column, text) in values.enumerated() { pieces.append(piece(text, 150 + Double(column) * 600, Double(row))) }
        }
        let reading = try XCTUnwrap(TableEngine.read(TableEngine.grid(from: pieces)))
        XCTAssertEqual(reading.verified, 3)
    }

    func testNoQuantityColumnReadAtAll() throws {
        // red quantities the photo reader missed: the column is empty on every row
        var rows = pharmacy
        for r in 1...10 { rows[r][2] = "" }
        let reading = try XCTUnwrap(TableEngine.read(rows))
        XCTAssertEqual(reading.lines.map(\.qty), [18, 5, 6, 6, 6, 4, 5, 5, 3, 5], "line total ÷ price")
        XCTAssertTrue(reading.addsUp, "trusted because they add up to 325,464")
        // without a total to add up to, none of them is trusted
        let noTotal = Array(rows.prefix(11))
        let unsure = try XCTUnwrap(TableEngine.read(noTotal))
        XCTAssertEqual(unsure.verified, 0)
        XCTAssertTrue(unsure.lines.allSatisfy { $0.reads == 1 && !$0.warn.isEmpty })
    }

    func testNoTableNothingRead() {
        XCTAssertNil(TableEngine.read([["Thank you for your order"], ["See you soon"]]))
        XCTAssertNil(TableEngine.read([]))
    }

    func testNumbersInCells() {
        XCTAssertEqual(TableEngine.number("1,211.70"), 1211.7)
        XCTAssertEqual(TableEngine.number("17,760,756.55"), 17_760_756.55)
        XCTAssertEqual(TableEngine.number("4.394,25"), 4394.25)
        XCTAssertEqual(TableEngine.number("0,89"), 0.89)
        XCTAssertEqual(TableEngine.number("1.234.567"), 1_234_567)
        XCTAssertEqual(TableEngine.number("٤٬٤٤١٫٥٠"), 4441.5)
        XCTAssertEqual(TableEngine.number("9,800.00 IQD"), 9800)
        XCTAssertEqual(TableEngine.number("£4.50"), 4.5)
        XCTAssertEqual(TableEngine.number("(12.00)"), -12)
        XCTAssertEqual(TableEngine.number("4.394.25"), 4394.25, "a comma read as a dot")
        XCTAssertEqual(TableEngine.number("4,394,25"), 4394.25)
        XCTAssertNil(TableEngine.number("2027-11-01"), "a date")
        XCTAssertNil(TableEngine.number("SX818"), "a batch code")
        XCTAssertNil(TableEngine.number("14TAB"))
        XCTAssertTrue(TableEngine.isDate("01/11/2027"))
        XCTAssertFalse(TableEngine.isDate("1,211.70"))
    }

    func testRowsAndColumnsFromLooseText() throws {
        // three printed rows; the reader joined "18 9,800.00" into one piece
        func piece(_ text: String, _ x: Double, _ y: Double, _ w: Double) -> TextPiece {
            TextPiece(text: text, confidence: 1, x: x, y: y, width: w, height: 20, angle: 0)
        }
        let pieces = [
            piece("Item Name", 150, 100, 120), piece("Qty", 400, 100, 40), piece("Price", 520, 100, 60), piece("Total", 660, 100, 60),
            piece("NEXIUM 14TAB 20MG", 150, 140, 200), piece("18 9,800.00", 460, 141, 170), piece("176,400.00", 660, 139, 110),
            piece("PARADOL 125MG", 140, 180, 160), piece("5", 400, 181, 12), piece("1,211.70", 520, 180, 90), piece("6,058.50", 660, 180, 90),
        ]
        let grid = TableEngine.grid(from: pieces)
        XCTAssertEqual(grid.count, 3)
        let reading = try XCTUnwrap(TableEngine.read(grid))
        XCTAssertEqual(reading.verified, 2)
        XCTAssertEqual(reading.lines.map(\.qty), [18, 5])
        XCTAssertEqual(reading.lines.map(\.unit), [9800, 1211.7])
    }

    func testAmountsInText() {
        XCTAssertEqual(TableEngine.amounts(in: "Total: 325,464.00\nBalance 18,086,220.55"), [325_464, 18_086_220.55])
    }
}
