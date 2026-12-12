import SwiftUI
import ChargeCheckCore

/// Till › Return or exchange: find the receipt (number, item or customer), then refund it or exchange items from it.
struct ReturnsPicker: View {
    let shop: String
    let onExchange: (ExchangeStart) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var till = TillStore.shared
    @State private var search = ""
    @State private var opened: Sale?

    /// This shop's sales from the last 90 days (newest first), or any that match what's typed.
    private var shown: [Sale] {
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-90 * 86_400))
        let q = TextTools.norm(search)
        let typed = search.trimmingCharacters(in: .whitespaces).lowercased()
        return till.sales.filter { sale in
            guard sale.refundOf == nil, sale.shop == shop || shop.isEmpty else { return false }
            guard !q.isEmpty else { return sale.at >= since }
            if till.number(sale).lowercased() == typed || "\(sale.number)" == typed { return true }
            if let name = till.customer(sale.customer)?.name, TextTools.norm(name).contains(q) { return true }
            return sale.lines.contains { TextTools.norm($0.name).contains(q) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                let sales = shown
                if sales.isEmpty {
                    Text(search.isEmpty ? String(localized: "No sales in the last 90 days.") : String(localized: "No receipt matches that."))
                        .foregroundStyle(.secondary)
                }
                ForEach(sales.prefix(150)) { sale in
                    Button {
                        opened = sale
                    } label: {
                        LabeledContent {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Money.format(sale.total)).monospacedDigit()
                                if till.isRefunded(sale) {
                                    Text("Refunded").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("#" + till.number(sale) + " · " + SalesText.time(sale.at))
                                Text(sale.lines.map(\.name).prefix(3).joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("Return or exchange")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: Text("Receipt number, item or customer"))
            .themedScreen()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }
                }
            }
            .sheet(item: $opened) { sale in
                SaleDetailView(sale: sale) { start in
                    onExchange(start)
                    dismiss()
                }
            }
        }
    }
}
