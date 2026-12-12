import XCTest
@testable import ChargeCheckCore

final class HospitalityTests: XCTestCase {
    func testSendingAgainOnlySendsWhatIsNew() {
        var sent: [String: Double] = [:]
        let first = Hospitality.unsent([("Burger", 2), ("Cola", 1)], sent: sent)
        XCTAssertEqual(first.map(\.name), ["Burger", "Cola"])
        sent = Hospitality.markSent(first, sent: sent)
        let second = Hospitality.unsent([("Burger", 2), ("Cola", 1), ("Burger", 1), ("Cake", 1)], sent: sent)
        XCTAssertEqual(second.map(\.name), ["Burger", "Cake"])
        XCTAssertEqual(second.first?.qty, 1)
        XCTAssertTrue(Hospitality.unsent([("Burger", 1)], sent: Hospitality.markSent(second, sent: sent)).isEmpty,
                      "taking one off after sending sends nothing")
    }

    func testASplitBillAddsUpToThePenny() {
        let shares = Hospitality.splitEvenly(100, ways: 3)
        XCTAssertEqual(shares, [33.34, 33.33, 33.33])
        XCTAssertEqual(shares.pennySum { $0 }, 100)
        XCTAssertEqual(Hospitality.splitEvenly(10.01, ways: 2), [5.01, 5.00])
        XCTAssertEqual(Hospitality.splitEvenly(10, ways: 0), [])
    }

    func testTipsAreRoundedAndKeptOutOfTakings() {
        XCTAssertEqual(Hospitality.tip(on: 47.30, percent: 12.5), 5.91)
        XCTAssertEqual(Hospitality.tip(on: 47.30, percent: 0), 0)
        XCTAssertEqual(Hospitality.cardCharge(cardPart: 47.30, tip: 5.91), 53.21)
        var sale = Sale(number: 1, shop: "", at: "2026-12-04T19:00:00Z", lines: [SaleLine(name: "Dinner", qty: 1, price: 47.30)], payment: .card)
        sale.tip = 5.91
        let s = SaleMaths.summary([sale])
        XCTAssertEqual(s.takings, 47.30, "the tip isn't takings")
        XCTAssertEqual(s.tips, 5.91)
        XCTAssertEqual(sale.payments.pennySum { $0.amount }, 47.30, "the bill's payments are unchanged")
    }

    func testATabTotalsItsLines() {
        let tab = OpenTab(shop: "", table: "t4", covers: 2, openedAt: "",
                          lines: [SaleLine(name: "Pasta", qty: 2, price: 11.95), SaleLine(name: "Wine", qty: 1, price: 6.10)])
        XCTAssertEqual(tab.total, 30.00)
    }
}
