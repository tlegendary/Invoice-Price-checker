import XCTest
@testable import ChargeCheckCore

final class AccountOverrunTests: XCTestCase {
    private let loyalty = LoyaltySettings(perPound: 1, worth: 0.01)
    private let ali = Customer(id: "ali", name: "Ali", tabLimit: 50, at: "")

    private func sale(_ id: String, _ at: String, till: String, price: Double, _ parts: [SalePayment], payment: PaymentKind) -> Sale {
        Sale(id: id, number: 1, shop: "", at: at, lines: [SaleLine(name: "x", qty: 1, price: price)],
             payment: payment, split: parts, till: till, customer: "ali")
    }

    func testTwoTillsSpendingTheSamePointsAreFlagged() {
        // 40 points from a £40 card sale, then two offline tills each spend 30 of them
        let earn = Sale(id: "0", number: 1, shop: "", at: "2026-11-01T09:00:00Z",
                        lines: [SaleLine(name: "x", qty: 1, price: 40)], payment: .card, customer: "ali")
        let a = sale("A", "2026-11-02T10:00:00Z", till: "A", price: 1,
                     [SalePayment(kind: .points, amount: 0.30, ref: "ali"), SalePayment(kind: .cash, amount: 0.70)], payment: .points)
        let b = sale("B", "2026-11-02T10:00:05Z", till: "B", price: 1,
                     [SalePayment(kind: .points, amount: 0.30, ref: "ali"), SalePayment(kind: .cash, amount: 0.70)], payment: .points)
        let found = AccountOverruns.find(customers: [ali], sales: [earn, a, b], events: [], loyalty: loyalty)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.kind, .points)
        XCTAssertEqual(found.first?.sale, "B", "the second spend is the one that went over")
        XCTAssertEqual(found.first?.over ?? 0, 20, accuracy: 0.001, "40 earned, 30 spent on A (its 70p earns none), 30 more on B: 20 short")
    }

    func testATabOverItsLimitIsFlaggedButPayingItOffClearsIt() {
        let first = sale("1", "2026-11-02T10:00:00Z", till: "A", price: 40, [SalePayment(kind: .tab, amount: 40, ref: "ali")], payment: .tab)
        let second = sale("2", "2026-11-02T10:00:03Z", till: "B", price: 30, [SalePayment(kind: .tab, amount: 30, ref: "ali")], payment: .tab)
        let found = AccountOverruns.find(customers: [ali], sales: [first, second], events: [], loyalty: loyalty)
        XCTAssertEqual(found.map(\.kind), [.tab])
        XCTAssertEqual(found.first?.over ?? 0, 20, accuracy: 0.001)

        let paid = CashEvent(shop: "", at: "2026-11-02T10:00:01Z", kind: .tabPaid, amount: 40, ref: "ali")
        XCTAssertEqual(AccountOverruns.find(customers: [ali], sales: [first, second], events: [paid], loyalty: loyalty), [],
                       "paid off in between: 30 is within the 50 limit")
    }

    func testExactlyAtTheLimitIsFine() {
        let s = sale("1", "2026-11-02T10:00:00Z", till: "A", price: 50, [SalePayment(kind: .tab, amount: 50, ref: "ali")], payment: .tab)
        XCTAssertEqual(AccountOverruns.find(customers: [ali], sales: [s], events: [], loyalty: loyalty), [])
    }

    func testPointsHistoryShowsEarnedAndSpent() {
        let s = sale("1", "2026-11-02T10:00:00Z", till: "A", price: 10,
                     [SalePayment(kind: .points, amount: 2, ref: "ali"), SalePayment(kind: .cash, amount: 8)], payment: .points)
        let change = CustomerMaths.pointsChange(s, loyalty: loyalty)
        XCTAssertEqual(change.spent, 200)
        XCTAssertEqual(change.earned, 8, "points are earned only on the money paid, not on points")
    }
}
