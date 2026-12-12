import Foundation

/// A table in a café or restaurant.
public struct DiningTable: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var seats: Int
    public var shop: String
    /// Last changed (ISO): the latest change wins when phones share tables.
    public var updated: String?
    /// Removed (kept so a phone that hasn't heard yet can't bring it back).
    public var removed: Bool?

    public init(id: String = UUID().uuidString, name: String, seats: Int = 4, shop: String = "", updated: String? = nil, removed: Bool? = nil) {
        self.id = id
        self.name = name
        self.seats = seats
        self.shop = shop
        self.updated = updated
        self.removed = removed
    }
}

/// What a table has ordered so far and not yet paid for.
public struct OpenTab: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var shop: String
    /// The table's id.
    public var table: String
    public var covers: Int
    public var openedAt: String
    public var openedBy: String?
    public var lines: [SaleLine]
    public var customer: String?
    /// How many of each item (by name) have already gone to the kitchen, so sending again only sends what's new.
    public var sent: [String: Double]
    /// Last changed (ISO). Phones share open orders; see `Hospitality.mergeTabs`. (Fields below since 9 Dec 2026.)
    public var updated: String?
    /// Paid (or cleared). Kept 30 days so a phone that hasn't heard yet can't bring it back as open. On a paid
    /// order `lines` are exactly what was paid for.
    public var closedAt: String?
    /// Two phones opened the same table at once: this order was joined into that one.
    public var mergedInto: String?
    /// Lines taken off (their ids), so another phone's older copy can't bring them back.
    public var removedLines: [String]?

    public init(id: String = UUID().uuidString, shop: String, table: String, covers: Int, openedAt: String,
                openedBy: String? = nil, lines: [SaleLine] = [], customer: String? = nil, sent: [String: Double] = [:],
                updated: String? = nil, closedAt: String? = nil, mergedInto: String? = nil, removedLines: [String]? = nil) {
        self.id = id
        self.shop = shop
        self.table = table
        self.covers = covers
        self.openedAt = openedAt
        self.openedBy = openedBy
        self.lines = lines
        self.customer = customer
        self.sent = sent
        self.updated = updated
        self.closedAt = closedAt
        self.mergedInto = mergedInto
        self.removedLines = removedLines
    }

    public var isOpen: Bool { closedAt == nil && mergedInto == nil }
    /// Items ordered on another phone after this table's bill was paid: an order of their own, to pay or clear.
    public var isLate: Bool { id.hasSuffix(Hospitality.lateSuffix) }

    /// What the table owes so far (lines after their discounts), to the penny.
    public var total: Double { Money.round2(lines.pennySum { $0.gross }) }
}

public enum Hospitality {
    /// The courses a ticket can be sent as. "" is "send now" (no course).
    public static let courses = ["", "Drinks", "Starters", "Mains", "Desserts"]

    /// What hasn't gone to the kitchen yet: for each item, how many more than were already sent. Items taken off the
    /// order after sending aren't sent as minus (the kitchen is told by the waiter).
    public static func unsent(_ lines: [(name: String, qty: Double)], sent: [String: Double]) -> [(name: String, qty: Double)] {
        var ordered: [String: Double] = [:]
        var order: [String] = []
        for line in lines where line.qty > 0 {
            if ordered[line.name] == nil { order.append(line.name) }
            ordered[line.name, default: 0] += line.qty
        }
        return order.compactMap { name in
            let more = (ordered[name] ?? 0) - (sent[name] ?? 0)
            return more > 0.0001 ? (name, more) : nil
        }
    }

    /// The new "already sent" record after sending `sending`.
    public static func markSent(_ sending: [(name: String, qty: Double)], sent: [String: Double]) -> [String: Double] {
        var after = sent
        for line in sending { after[line.name, default: 0] += line.qty }
        return after
    }

    /// A bill split into `ways` equal shares that add up exactly to the bill: the odd pennies go on the first shares.
    public static func splitEvenly(_ total: Double, ways: Int) -> [Double] {
        guard ways > 0, let whole = Pence(total) else { return [] }
        let each = whole.value / ways
        let extra = whole.value - each * ways
        return (0..<ways).map { Pence(value: each + ($0 < extra ? 1 : 0)).pounds }
    }

    /// A tip of `percent` on `amount`, rounded to the penny.
    public static func tip(on amount: Double, percent: Double) -> Double {
        guard amount > 0, percent > 0 else { return 0 }
        return Money.round2(amount * percent / 100)
    }

    /// What to put through the card machine: the card part of the bill plus the tip.
    public static func cardCharge(cardPart: Double, tip: Double) -> Double { Money.round2(cardPart + tip) }
}
