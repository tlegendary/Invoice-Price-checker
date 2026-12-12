import XCTest
@testable import ChargeCheckCore

final class ExchangeTests: XCTestCase {
    /// A £10 shirt (20% VAT) paid by card.
    private let shirt = Sale(id: "S", number: 1, shop: "", at: "2026-12-01T10:00:00Z",
                             lines: [SaleLine(id: "L", name: "Shirt", qty: 1, price: 10, vat: 20)], payment: .card)

    private func newSale(_ price: Double, refund: String, _ parts: [SalePayment]) -> Sale {
        Sale(id: "N", number: 3, shop: "", at: "2026-12-02T10:00:00Z", lines: [SaleLine(name: "Jacket", qty: 1, price: price, vat: 20)],
             payment: .exchange, split: parts)
    }

    func testSettlingAlwaysAddsUp() {
        XCTAssertEqual(Exchanges.settle(credit: 10, newTotal: 15), ExchangeSettlement(credit: 10, used: 10, giveBack: 0, toPay: 5))
        XCTAssertEqual(Exchanges.settle(credit: 10, newTotal: 6.5), ExchangeSettlement(credit: 10, used: 6.5, giveBack: 3.5, toPay: 0))
        XCTAssertEqual(Exchanges.settle(credit: 0.3, newTotal: 0.1 + 0.2), ExchangeSettlement(credit: 0.3, used: 0.3, giveBack: 0, toPay: 0))
        XCTAssertEqual(Exchanges.settle(credit: 10, newTotal: 10), ExchangeSettlement(credit: 10, used: 10, giveBack: 0, toPay: 0))
    }

    func testDearerItemThePaysTheDifferenceAndTakingsAreTheDifference() {
        let back = Exchanges.refund(of: shirt, quantities: ["L": 1], number: 2, at: "2026-12-02T10:00:00Z", cashier: nil,
                                    earlier: [], newSale: "N", used: 10, id: "R")
        XCTAssertEqual(back.refundOf, "S")
        XCTAssertEqual(back.total, -10, accuracy: 0.001)
        XCTAssertEqual(back.payments, [SalePayment(kind: .exchange, amount: -10, ref: "N")], "nothing goes back to the card")
        let jacket = newSale(15, refund: "R", [SalePayment(kind: .exchange, amount: 10, ref: "R"), SalePayment(kind: .cash, amount: 5)])

        let day = SaleMaths.summary([back, jacket])
        XCTAssertEqual(day.takings, 5, accuracy: 0.001)
        XCTAssertEqual(day.vat, 0.83, accuracy: 0.001, "£15 − £10, VAT on both")
        XCTAssertEqual(day.byPayment[.cash] ?? 0, 5, accuracy: 0.001)
        XCTAssertEqual(day.byPayment[.exchange] ?? 0, 0, accuracy: 0.001, "the two halves cancel out")
        XCTAssertNil(day.byPayment[.card])
        XCTAssertEqual(SaleMaths.refundable(shirt, refunds: [back]), [:], "the shirt can't be refunded again")
    }

    func testCheaperItemGivesTheRestBackToTheCard() {
        let back = Exchanges.refund(of: shirt, quantities: ["L": 1], number: 2, at: "2026-12-02T10:00:00Z", cashier: nil,
                                    earlier: [], newSale: "N", used: 6.5, id: "R")
        XCTAssertEqual(back.payments, [SalePayment(kind: .exchange, amount: -6.5, ref: "N"),
                                       SalePayment(kind: .card, amount: -3.5, verified: false)])
        XCTAssertEqual(back.payments.pennySum(\.amount), back.total, accuracy: 0.001, "the refund is paid in full")
        let socks = newSale(6.5, refund: "R", [SalePayment(kind: .exchange, amount: 6.5, ref: "R")])
        let day = SaleMaths.summary([back, socks])
        XCTAssertEqual(day.takings, -3.5, accuracy: 0.001)
        XCTAssertEqual(day.byPayment[.card] ?? 0, -3.5, accuracy: 0.001)
        XCTAssertNil(day.byPayment[.cash], "never cash for a card purchase")
    }

    func testTheRestCanGoOnTheirAccount() {
        let back = Exchanges.refund(of: shirt, quantities: ["L": 1], number: 2, at: "", cashier: nil, earlier: [], newSale: "N",
                                    used: 6.5, toAccount: "ali")
        XCTAssertEqual(back.payments.last, SalePayment(kind: .tab, amount: -3.5, ref: "ali"))
    }

    func testUsingMoreThanTheCreditIsCapped() {
        let back = Exchanges.refund(of: shirt, quantities: ["L": 1], number: 2, at: "", cashier: nil, earlier: [], newSale: "N", used: 25)
        XCTAssertEqual(back.payments, [SalePayment(kind: .exchange, amount: -10, ref: "N")])
    }

    func testCreditFollowsTheRefundIncludingDiscounts() {
        var line = SaleLine(id: "L", name: "Shirt", qty: 2, price: 10, vat: 20)
        line.discount = 4
        let sale = Sale(id: "S", number: 1, shop: "", at: "", lines: [line], payment: .cash)
        XCTAssertEqual(Exchanges.credit(sale, quantities: ["L": 1], earlier: []), 8, accuracy: 0.001, "half the £4 off comes back off")
    }

    func testRefundingTheNewSaleSendsTheExchangedPartBackToTheOriginalCard() {
        let back = Exchanges.refund(of: shirt, quantities: ["L": 1], number: 2, at: "", cashier: nil, earlier: [], newSale: "N",
                                    used: 10, id: "R")
        let jacket = newSale(15, refund: "R", [SalePayment(kind: .exchange, amount: 10, ref: "R"), SalePayment(kind: .cash, amount: 5)])
        let tenders = SaleMaths.refundTenders(jacket, amount: -15, earlier: [])
        let resolved = Exchanges.resolve(tenders, sales: [shirt, back, jacket])
        XCTAssertFalse(resolved.contains { $0.kind == .exchange }, "the customer can't spend 'exchange'")
        XCTAssertEqual(resolved.filter { $0.kind == .card }.pennySum(\.amount), -10, accuracy: 0.001)
        XCTAssertEqual(resolved.filter { $0.kind == .cash }.pennySum(\.amount), -5, accuracy: 0.001)

        // after that refund, nothing more can go back to the shirt's card
        let first = Sale(id: "F", number: 4, shop: "", at: "", lines: [], payment: .card, refundOf: "N", split: resolved)
        let again = Exchanges.resolve([SalePayment(kind: .exchange, amount: -2, ref: "R")], sales: [shirt, back, jacket, first])
        XCTAssertEqual(again, [SalePayment(kind: .cash, amount: -2, via: "R")], "the card has had its £10 back: the rest comes from the drawer")
        XCTAssertTrue(resolved.filter { $0.kind == .card }.allSatisfy { $0.via == "R" }, "marked as going back through the exchange")
    }

    func testAnExchangeThatCantBeTracedComesFromTheDrawer() {
        XCTAssertEqual(Exchanges.resolve([SalePayment(kind: .exchange, amount: -4, ref: "gone")], sales: []),
                       [SalePayment(kind: .cash, amount: -4)])
    }

    func testANewerWayOfPayingReadsAsOtherInsteadOfLosingTheSale() throws {
        let unknown = try JSONDecoder().decode(SalePayment.self, from: Data(#"{"kind":"crypto","amount":2}"#.utf8))
        XCTAssertEqual(unknown.kind, .other)
        let known = try JSONDecoder().decode(SalePayment.self, from: Data(#"{"kind":"exchange","amount":2}"#.utf8))
        XCTAssertEqual(known.kind, .exchange)
        let back = try JSONDecoder().decode(SalePayment.self, from: JSONEncoder().encode(SalePayment(kind: .layaway, amount: 1)))
        XCTAssertEqual(back.kind, .layaway)
    }
}
