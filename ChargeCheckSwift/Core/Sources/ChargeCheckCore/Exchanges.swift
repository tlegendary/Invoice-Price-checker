import Foundation

/// How an exchange comes out: what was brought back is worth `credit`; `used` of it pays for the new items, then
/// either the customer pays `toPay` more or gets `giveBack`. Never both.
public struct ExchangeSettlement: Equatable, Sendable {
    public var credit: Double
    public var used: Double
    public var giveBack: Double
    public var toPay: Double
}

/// Exchanges at the till: items brought back, their value put towards new ones, the difference paid or given back.
/// Two sales are recorded together: the refund of what came back and the new sale. Their `.exchange` parts point at
/// each other and cancel out, so takings, VAT, stock and the drawer all come out at the difference.
public enum Exchanges {
    /// What the items brought back are worth: what a refund of them would pay back (discounts shared as a refund does).
    public static func credit(_ sale: Sale, quantities: [String: Double], earlier: [Sale]) -> Double {
        let draft = SaleMaths.refund(of: sale, quantities: quantities, number: 0, at: "", earlier: earlier)
        return Money.round2(abs(draft.total))
    }

    /// In pence, so it always adds up: used + giveBack = credit, used + toPay = the new items.
    public static func settle(credit: Double, newTotal: Double) -> ExchangeSettlement {
        let c = max(0, Pence(credit)?.value ?? 0)
        let n = max(0, Pence(newTotal)?.value ?? 0)
        let used = min(c, n)
        return ExchangeSettlement(credit: Pence(value: c).pounds, used: Pence(value: used).pounds,
                                  giveBack: Pence(value: c - used).pounds, toPay: Pence(value: n - used).pounds)
    }

    /// The refund of the items brought back, settled as an exchange: `used` goes to the new sale (`newSale`: its id),
    /// the rest back the way it was paid (card first, as any refund), or onto the customer's account (`toAccount`).
    public static func refund(of sale: Sale, quantities: [String: Double], number: Int, at: String, cashier: String?,
                              earlier: [Sale], newSale: String, used: Double, toAccount: String? = nil, id: String = UUID().uuidString) -> Sale {
        let draft = SaleMaths.refund(of: sale, quantities: quantities, number: number, at: at, cashier: cashier, earlier: earlier)
        var refund = Sale(id: id, number: number, shop: draft.shop, at: at, lines: draft.lines, payment: .exchange,
                          refundOf: sale.id, cashier: cashier, customer: sale.customer)
        let credit = Pence(abs(draft.total))?.value ?? 0
        let usedPence = min(credit, max(0, Pence(used)?.value ?? 0))
        var parts: [SalePayment] = []
        if usedPence > 0 { parts.append(SalePayment(kind: .exchange, amount: -Pence(value: usedPence).pounds, ref: newSale)) }
        let rest = credit - usedPence
        if rest > 0 {
            let back = -Pence(value: rest).pounds
            if let account = toAccount {
                parts.append(SalePayment(kind: .tab, amount: back, ref: account))
            } else {
                parts += SaleMaths.refundTenders(sale, amount: back, earlier: earlier)
            }
        }
        refund.split = parts
        refund.payment = parts.max { abs($0.amount) < abs($1.amount) }?.kind ?? .exchange
        return refund
    }

    /// A refund of a sale that was paid (partly) by an exchange: that share goes back the way the items brought back
    /// were first paid (card first, never more to a card than it paid), not as "exchange", which the customer can't
    /// spend. Exchanges of exchanges are followed back; anything that can't be traced comes from the drawer.
    public static func resolve(_ parts: [SalePayment], sales: [Sale], depth: Int = 0) -> [SalePayment] {
        var out: [SalePayment] = []
        for part in parts {
            guard part.kind == .exchange else {
                out.append(part)
                continue
            }
            guard depth < 5, let back = sales.first(where: { $0.id == part.ref && $0.refundOf != nil }),
                  let original = sales.first(where: { $0.id == back.refundOf }) else {
                out.append(SalePayment(kind: .cash, amount: part.amount))
                continue
            }
            // what's already gone back for the original: its own refunds, and money given back through this exchange
            var earlier = sales.filter { $0.refundOf == original.id }
            let through = sales.filter { $0.refundOf != nil }.flatMap { $0.payments.filter { $0.via == back.id } }
            if !through.isEmpty {
                earlier.append(Sale(id: "via-" + back.id, number: 0, shop: original.shop, at: "", lines: [], payment: .cash,
                                    refundOf: original.id, split: through))
            }
            let tenders = SaleMaths.refundTenders(original, amount: part.amount, earlier: earlier).map { tender -> SalePayment in
                var tender = tender
                if tender.kind != .exchange { tender.via = back.id }
                return tender
            }
            out += resolve(tenders, sales: sales, depth: depth + 1)
        }
        return out
    }
}
