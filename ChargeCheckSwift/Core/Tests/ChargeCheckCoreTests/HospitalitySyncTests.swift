import XCTest
@testable import ChargeCheckCore

final class HospitalitySyncTests: XCTestCase {
    private func line(_ id: String, _ name: String, qty: Double = 1, price: Double = 5) -> SaleLine {
        SaleLine(id: id, name: name, qty: qty, price: price, vat: 20)
    }
    private func tab(_ id: String = "T", table: String = "t1", opened: String = "2026-12-09T12:00:00Z", updated: String,
                     _ lines: [SaleLine], sent: [String: Double] = [:], closed: String? = nil, removed: [String]? = nil) -> OpenTab {
        OpenTab(id: id, shop: "", table: table, covers: 2, openedAt: opened, lines: lines, sent: sent, updated: updated,
                closedAt: closed, removedLines: removed)
    }
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T13:00:00Z")!

    func testTwoWaitersAddingToTheSameTableKeepBothItems() {
        let a = tab(updated: "2026-12-09T12:05:00Z", [line("1", "Tea"), line("2", "Cake")])
        let b = tab(updated: "2026-12-09T12:06:00Z", [line("1", "Tea"), line("3", "Soup")])
        let merged = Hospitality.mergeTabs([[a], [b]], now: now)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(Set(merged[0].lines.map(\.id)), ["1", "2", "3"])
        XCTAssertEqual(merged[0].total, 15, accuracy: 0.001)
        // the same both ways round: every phone ends up agreeing
        XCTAssertEqual(Set(Hospitality.mergeTabs([[b], [a]], now: now)[0].lines.map(\.id)), ["1", "2", "3"])
    }

    func testAnItemTakenOffOnOnePhoneStaysOff() {
        let old = tab(updated: "2026-12-09T12:05:00Z", [line("1", "Tea"), line("2", "Cake")])
        let edited = tab(updated: "2026-12-09T12:07:00Z", [line("1", "Tea")], removed: ["2"])
        XCTAssertEqual(Hospitality.mergeTabs([[old], [edited]], now: now)[0].lines.map(\.id), ["1"])
    }

    func testTheLatestEditOfAnItemWins() {
        let a = tab(updated: "2026-12-09T12:05:00Z", [line("1", "Tea", qty: 1)])
        let b = tab(updated: "2026-12-09T12:08:00Z", [line("1", "Tea", qty: 3)])
        XCTAssertEqual(Hospitality.mergeTabs([[a], [b]], now: now)[0].lines[0].qty, 3)
    }

    func testPaidStaysPaidAndItemsAddedAfterBecomeTheirOwnOrder() {
        // phone A took payment for tea and cake; meanwhile phone B added soup
        let paid = tab(updated: "2026-12-09T12:10:00Z", [line("1", "Tea"), line("2", "Cake")], sent: ["Tea": 1, "Cake": 1, "Soup": 1],
                       closed: "2026-12-09T12:10:00Z")
        let added = tab(updated: "2026-12-09T12:11:00Z", [line("1", "Tea"), line("2", "Cake"), line("3", "Soup")], sent: ["Soup": 1])
        let merged = Hospitality.mergeTabs([[paid], [added]], now: now)
        let closed = merged.first { $0.id == "T" }!
        XCTAssertNotNil(closed.closedAt, "never back to open: it was paid")
        XCTAssertEqual(closed.lines.map(\.id), ["1", "2"], "exactly what was paid for")
        let late = merged.first { $0.isLate }!
        XCTAssertTrue(late.isOpen)
        XCTAssertEqual(late.lines.map(\.id), ["3"], "the soup isn't lost")
        XCTAssertEqual(late.table, "t1")
        XCTAssertEqual(late.sent, ["Soup": 1], "already sent to the kitchen: not sent again")
        // merging again (on any phone) gives the same result, not a second late order
        let again = Hospitality.mergeTabs([merged, [added]], now: now)
        XCTAssertEqual(again.filter(\.isLate).count, 1)
        XCTAssertEqual(again.first { $0.isLate }!.lines.map(\.id), ["3"])
    }

    func testOnceTheLateOrderIsPaidNothingComesBack() {
        let paid = tab(updated: "2026-12-09T12:10:00Z", [line("1", "Tea")], closed: "2026-12-09T12:10:00Z")
        let added = tab(updated: "2026-12-09T12:11:00Z", [line("1", "Tea"), line("3", "Soup")])
        var merged = Hospitality.mergeTabs([[paid], [added]], now: now)
        let i = merged.firstIndex { $0.isLate }!
        merged[i].closedAt = "2026-12-09T12:20:00Z"
        merged[i].updated = "2026-12-09T12:20:00Z"
        let after = Hospitality.mergeTabs([merged, [added]], now: now)
        XCTAssertTrue(after.allSatisfy { !$0.isOpen }, "both paid; the soup isn't charged twice")
    }

    func testTwoPhonesOpeningTheSameTableBecomeOneOrder() {
        let first = tab("A", opened: "2026-12-09T12:00:00Z", updated: "2026-12-09T12:01:00Z", [line("1", "Tea")])
        let second = tab("B", opened: "2026-12-09T12:00:30Z", updated: "2026-12-09T12:02:00Z", [line("2", "Coffee")])
        let merged = Hospitality.mergeTabs([[first], [second]], now: now)
        let open = merged.filter(\.isOpen)
        XCTAssertEqual(open.map(\.id), ["A"], "the one opened first")
        XCTAssertEqual(Set(open[0].lines.map(\.id)), ["1", "2"])
        XCTAssertEqual(merged.first { $0.id == "B" }?.mergedInto, "A")
        XCTAssertEqual(Hospitality.follow("B", in: merged), "A")
        // phone B, not yet told, adds more to B: it still ends up on A
        let more = tab("B", opened: "2026-12-09T12:00:30Z", updated: "2026-12-09T12:03:00Z", [line("2", "Coffee"), line("4", "Toast")])
        let later = Hospitality.mergeTabs([merged, [more]], now: now)
        XCTAssertEqual(later.filter(\.isOpen).map(\.id), ["A"])
        XCTAssertEqual(Set(later.first { $0.id == "A" }!.lines.map(\.id)), ["1", "2", "4"])
    }

    func testDifferentTablesStayApart() {
        let a = tab("A", table: "t1", updated: "x", [line("1", "Tea")])
        let b = tab("B", table: "t2", updated: "x", [line("2", "Tea")])
        XCTAssertEqual(Hospitality.mergeTabs([[a, b]], now: now).filter(\.isOpen).count, 2)
    }

    func testSavingKeepsItemsAnotherPhoneAddedAndRemembersWhatWasTakenOff() {
        let stored = tab(updated: "2026-12-09T12:05:00Z", [line("1", "Tea"), line("2", "Cake"), line("3", "Soup")])
        // this till loaded tea and cake, took the cake off and added juice; soup came from another phone since
        let edited = tab(updated: "old", [line("1", "Tea"), line("5", "Juice")])
        let saved = Hospitality.apply(edited, removing: ["2"], to: stored, at: "2026-12-09T12:09:00Z")
        XCTAssertEqual(saved.lines.map(\.id), ["1", "5", "3"])
        XCTAssertEqual(saved.removedLines, ["2"])
        XCTAssertEqual(saved.updated, "2026-12-09T12:09:00Z")
        var paid = stored
        paid.closedAt = "2026-12-09T12:08:00Z"
        XCTAssertEqual(Hospitality.apply(edited, removing: [], to: paid, at: "z").closedAt, paid.closedAt, "paid stays paid")
    }

    func testTablesLatestChangeWinsAndRemovedStaysRemoved() {
        let old = DiningTable(id: "t1", name: "Table 1", seats: 4, updated: "2026-12-09T10:00:00Z")
        let renamed = DiningTable(id: "t1", name: "Window", seats: 4, updated: "2026-12-09T11:00:00Z")
        XCTAssertEqual(Hospitality.mergeTables([[old], [renamed]], now: now).first?.name, "Window")
        XCTAssertEqual(Hospitality.mergeTables([[renamed], [old]], now: now).first?.name, "Window")
        let gone = DiningTable(id: "t1", name: "Window", seats: 4, updated: "2026-12-09T12:00:00Z", removed: true)
        XCTAssertEqual(Hospitality.mergeTables([[renamed], [gone]], now: now).first?.removed, true)
    }

    func testOldPaidOrdersAreForgottenAfterThirtyDays() {
        let paid = tab(updated: "2026-10-01T12:00:00Z", [line("1", "Tea")], closed: "2026-10-01T12:00:00Z")
        let open = tab("O", updated: "2026-10-01T12:00:00Z", [line("2", "Tea")])
        XCTAssertEqual(Hospitality.mergeTabs([[paid, open]], now: now).map(\.id), ["O"], "an open order is never dropped")
    }

    func testOrdersSavedBeforeSharingStillRead() throws {
        let old = #"{"id":"T","shop":"","table":"t1","covers":2,"openedAt":"x","lines":[],"sent":{}}"#
        let decoded = try JSONDecoder().decode(OpenTab.self, from: Data(old.utf8))
        XCTAssertTrue(decoded.isOpen)
        XCTAssertNil(decoded.updated)
    }
}
