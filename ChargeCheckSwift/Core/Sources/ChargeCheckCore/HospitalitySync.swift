import Foundation

/// Tables and open orders shared between phones (each phone writes its own copy; every phone merges them all the same
/// way, so they all end up agreeing). The rules, chosen so no item is ever lost or billed twice:
/// - Tables: the latest change wins; a removed table stays removed.
/// - An order's items: every phone's items are kept; for an item edited on two phones the latest edit wins; an item
///   taken off on any phone stays off.
/// - Paid: once paid on any phone, it stays paid, with exactly what was paid for. Items another phone added that
///   weren't on the bill become an order of their own ("ordered after the bill was paid") to take payment for or clear.
/// - Two phones open the same free table at once: the two orders become one (the one opened first).
extension Hospitality {
    public static let lateSuffix = "+late"
    /// How long paid orders and removed tables are kept, so a phone that was off can't bring them back.
    public static let keepDays = 30.0

    public static func mergeTables(_ lists: [[DiningTable]], now: Date = Date()) -> [DiningTable] {
        var best: [String: DiningTable] = [:]
        var order: [String] = []
        for list in lists {
            for table in list {
                guard let have = best[table.id] else {
                    best[table.id] = table
                    order.append(table.id)
                    continue
                }
                let a = have.updated ?? "", b = table.updated ?? ""
                if b > a || (b == a && table.removed == true) { best[table.id] = table }
            }
        }
        let cutoff = iso(now.addingTimeInterval(-keepDays * 86_400))
        return order.compactMap { best[$0] }.filter { $0.removed != true || ($0.updated ?? "") >= cutoff }
    }

    public static func mergeTabs(_ lists: [[OpenTab]], now: Date = Date()) -> [OpenTab] {
        var copies: [String: [OpenTab]] = [:]
        var order: [String] = []
        for list in lists {
            for tab in list {
                if copies[tab.id] == nil { order.append(tab.id) }
                copies[tab.id, default: []].append(tab)
            }
        }
        // 1. two phones opened the same table at once: the later order joins the earlier one
        var combined = order.map { combine(copies[$0] ?? []).tab }
        let open = combined.filter { $0.isOpen && !$0.isLate }
        for group in Dictionary(grouping: open, by: \.table).values where group.count > 1 {
            let keeper = group.min { ($0.openedAt, $0.id) < ($1.openedAt, $1.id) }!
            for other in group where other.id != keeper.id {
                for i in copies[other.id]!.indices { copies[other.id]![i].mergedInto = keeper.id }
            }
        }
        // a joined order's items count as the other order's (every time: its phone may still be adding to it)
        combined = order.map { combine(copies[$0] ?? []).tab }
        for joined in combined {
            guard let into = joined.mergedInto, copies[into] != nil, into != joined.id else { continue }
            let latest = (copies[joined.id] ?? []).max { ($0.updated ?? "") < ($1.updated ?? "") }
            var copy = joined
            copy.id = into
            copy.closedAt = nil
            copy.mergedInto = nil
            copy.openedAt = latest?.openedAt ?? joined.openedAt
            copy.updated = "" // its items count, never its covers or customer over the order it joined
            copies[into]!.append(copy)
        }
        // 2. each order, then any items added after it was paid (and after that order was paid, and so on)
        var queue = order.sorted { $0.components(separatedBy: lateSuffix).count < $1.components(separatedBy: lateSuffix).count }
        var result: [OpenTab] = []
        var index = 0
        while index < queue.count {
            let id = queue[index]
            index += 1
            let (tab, late) = combine(copies[id] ?? [])
            result.append(tab)
            if let late {
                copies[late.id, default: []].append(late)
                if !queue.contains(late.id) { queue.append(late.id) }
            }
        }
        let cutoff = iso(now.addingTimeInterval(-keepDays * 86_400))
        return result.filter { $0.isOpen || ($0.closedAt ?? $0.updated ?? $0.openedAt) >= cutoff }
    }

    /// One order from every phone's copy of it, and the items left over after it was paid (as their own order).
    static func combine(_ copies: [OpenTab]) -> (tab: OpenTab, late: OpenTab?) {
        let newestFirst = copies.sorted { ($0.updated ?? "") > ($1.updated ?? "") }
        guard var tab = newestFirst.first else { preconditionFailure("an order with no copies") }
        let removed = Set(copies.flatMap { $0.removedLines ?? [] })
        var lines: [String: SaleLine] = [:]
        var lineOrder: [String] = []
        for copy in newestFirst {
            for line in copy.lines where lines[line.id] == nil {
                lines[line.id] = line
                lineOrder.append(line.id)
            }
        }
        tab.lines = lineOrder.filter { !removed.contains($0) }.compactMap { lines[$0] }
        tab.removedLines = removed.isEmpty ? nil : removed.sorted()
        tab.sent = copies.reduce(into: [String: Double]()) { out, copy in
            for (name, qty) in copy.sent { out[name] = max(out[name] ?? 0, qty) }
        }
        tab.closedAt = copies.compactMap(\.closedAt).min()
        tab.mergedInto = copies.compactMap(\.mergedInto).min()
        // the copy that was paid says what was paid for
        guard let paid = copies.filter({ $0.closedAt != nil && $0.mergedInto == nil }).min(by: { $0.closedAt! < $1.closedAt! }) else {
            return (tab, nil)
        }
        let billed = Set(paid.lines.map(\.id))
        let extra = tab.lines.filter { !billed.contains($0.id) }
        tab.lines = paid.lines
        tab.customer = paid.customer
        guard !extra.isEmpty else { return (tab, nil) }
        return (tab, late(after: tab, lines: extra, at: paid.closedAt!))
    }

    /// The order for items added after `paid` was paid. What was already sent to the kitchen for them stays sent.
    public static func late(after paid: OpenTab, lines: [SaleLine], at: String) -> OpenTab {
        var paidQty: [String: Double] = [:]
        for line in paid.lines { paidQty[line.name, default: 0] += line.qty }
        var lateQty: [String: Double] = [:]
        for line in lines { lateQty[line.name, default: 0] += line.qty }
        var sent: [String: Double] = [:]
        for (name, qty) in lateQty {
            let left = (paid.sent[name] ?? 0) - (paidQty[name] ?? 0)
            if left > 0.0001 { sent[name] = min(qty, left) }
        }
        return OpenTab(id: paid.id + lateSuffix, shop: paid.shop, table: paid.table, covers: paid.covers, openedAt: at,
                       openedBy: paid.openedBy, lines: lines, customer: paid.customer, sent: sent, updated: at)
    }

    /// A till saves its version of an order (`edited`) over the stored one: items the till didn't have (another phone
    /// added them since) stay, `removing` (taken off at this till) stay off, and paid or joined stays so.
    public static func apply(_ edited: OpenTab, removing: Set<String>, to stored: OpenTab, at: String) -> OpenTab {
        var out = edited
        out.id = stored.id
        let mine = Set(edited.lines.map(\.id))
        let gone = Set(stored.removedLines ?? []).union(edited.removedLines ?? []).union(removing).subtracting(mine)
        out.lines = edited.lines + stored.lines.filter { !mine.contains($0.id) && !gone.contains($0.id) }
        out.removedLines = gone.isEmpty ? nil : gone.sorted()
        out.sent = stored.sent.merging(edited.sent) { max($0, $1) }
        out.closedAt = stored.closedAt
        out.mergedInto = stored.mergedInto
        out.updated = at
        return out
    }

    /// The order an id now lives in (following "joined into").
    public static func follow(_ id: String, in tabs: [OpenTab]) -> String {
        var current = id
        for _ in 0..<8 {
            guard let next = tabs.first(where: { $0.id == current })?.mergedInto, next != current else { break }
            current = next
        }
        return current
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
