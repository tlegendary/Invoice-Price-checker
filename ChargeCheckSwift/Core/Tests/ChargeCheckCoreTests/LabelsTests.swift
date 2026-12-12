import XCTest
@testable import ChargeCheckCore

final class LabelsTests: XCTestCase {
    func testLabelsFillTheSheetAcrossThenDown() {
        let sheet = LabelSheet.common[1] // 3 × 8
        XCTAssertEqual(sheet.perPage, 24)
        let first = sheet.place(0), second = sheet.place(1), fourth = sheet.place(3), next = sheet.place(24)
        XCTAssertEqual(first.page, 0)
        XCTAssertGreaterThan(second.x, first.x)
        XCTAssertEqual(second.y, first.y)
        XCTAssertEqual(fourth.x, first.x, accuracy: 0.001)
        XCTAssertGreaterThan(fourth.y, first.y)
        XCTAssertEqual(next.page, 1)
        XCTAssertEqual(sheet.pages(for: 25), 2)
        XCTAssertEqual(sheet.pages(for: 0), 0)
        // the last label stays on the page
        let last = sheet.place(23)
        XCTAssertLessThanOrEqual(last.x + sheet.labelWidth, LabelSheet.a4Width + 0.001)
        XCTAssertLessThanOrEqual(last.y + sheet.labelHeight, LabelSheet.a4Height + 0.001)
    }

    func testCopiesAndBarcodes() {
        let label = ShelfLabel(name: "Milk 2L", price: "£1.65", barcode: "5000128104517")
        XCTAssertEqual(Labels.expand([(label, 3), (label, 0)]).count, 3)
        XCTAssertTrue(Labels.isEAN("5000128104517"))
        XCTAssertFalse(Labels.isEAN("5000128104518"), "wrong check digit")
        XCTAssertTrue(Labels.isEAN("96385074"))
        XCTAssertEqual(Labels.printable(" ABC-123 "), "ABC-123")
        XCTAssertNil(Labels.printable("حليب"))
        XCTAssertNil(Labels.printable(""))
    }
}
