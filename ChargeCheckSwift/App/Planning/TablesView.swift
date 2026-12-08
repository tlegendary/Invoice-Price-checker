import SwiftUI
import ChargeCheckCore

/// The café's or restaurant's tables: which are free, which have an order open, what they owe and for how long.
struct TablesView: View {
    let shop: String
    let pick: (OpenTab) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @ObservedObject private var till = TillStore.shared
    @State private var editing: DiningTable?
    @State private var seating: DiningTable?

    private var tables: [DiningTable] { till.tables.filter { $0.shop == shop || $0.shop.isEmpty } }
    private var late: [OpenTab] { till.lateTabs.filter { tab in tables.contains { $0.id == tab.table } } }

    var body: some View {
        NavigationStack {
            ScrollView {
                if tables.isEmpty {
                    ContentUnavailableView {
                        Label("No tables yet", systemImage: "fork.knife")
                    } description: {
                        Text("Add your tables, then tap one to start its order. Send each course to the kitchen and take payment when they're done.")
                    } actions: {
                        Button("Add a table") { editing = DiningTable(name: String(localized: "Table \(tables.count + 1)"), shop: shop) }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 40)
                }
                if !late.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Ordered after the bill was paid", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text("Another phone added these after the table paid. Take payment, or take the items off.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        ForEach(late) { tab in
                            Button {
                                pick(tab)
                                dismiss()
                            } label: {
                                LabeledContent(till.tables.first { $0.id == tab.table }?.name ?? "") {
                                    Text(Money.format(tab.total)).monospacedDigit()
                                }
                                .padding(DS.pad)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.corner))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding([.horizontal, .top])
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: DS.gap)], spacing: DS.gap) {
                    ForEach(tables) { table in
                        tile(table)
                    }
                }
                .padding()
            }
            .refreshable { await till.sync(context: context) }
            .task { await till.sync(context: context) }
            .navigationTitle("Tables")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editing = DiningTable(name: String(localized: "Table \(tables.count + 1)"), shop: shop)
                    } label: { Label("Add a table", systemImage: "plus") }
                }
            }
            .sheet(item: $editing) { table in
                TableEditor(table: table)
                    .presentationDetents([.medium])
            }
            .confirmationDialog(String(localized: "How many people?"), isPresented: Binding(get: { seating != nil }, set: { if !$0 { seating = nil } }),
                                titleVisibility: .visible) {
                if let table = seating {
                    ForEach(1...max(1, min(table.seats, 10)), id: \.self) { people in
                        Button(String(localized: "\(people) people")) {
                            let tab = till.openTab(table: table.id, shop: shop, covers: people)
                            seating = nil
                            pick(tab)
                            dismiss()
                        }
                    }
                }
                Button("Cancel", role: .cancel) { seating = nil }
            }
        }
    }

    @ViewBuilder
    private func tile(_ table: DiningTable) -> some View {
        let tab = till.tab(on: table.id)
        Button {
            if let tab {
                pick(tab)
                dismiss()
            } else {
                seating = table
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(table.name).font(.headline).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: tab == nil ? "circle" : "circle.fill")
                        .foregroundStyle(tab == nil ? Color.secondary : Color.accentColor)
                        .accessibilityHidden(true)
                }
                if let tab {
                    Text(Money.format(tab.total)).font(.title3.weight(.bold)).monospacedDigit()
                    Text("\(tab.covers) people · \(minutes(since: tab.openedAt)) min")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Available").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    Text("\(table.seats) seats").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .padding(DS.pad)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.corner))
            .overlay(RoundedRectangle(cornerRadius: DS.corner).stroke(tab == nil ? Color.clear : Color.accentColor, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { editing = table } label: { Label("Edit", systemImage: "pencil") }
            if let tab, tab.lines.isEmpty {
                // opened by mistake: nothing on it, so nothing to pay
                Button(role: .destructive) {
                    till.closeTab(tab.id, billed: [])
                } label: {
                    Label("Clear this table", systemImage: "xmark.circle")
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func minutes(since iso: String) -> Int {
        guard let start = ISO8601DateFormatter().date(from: iso) else { return 0 }
        return max(0, Int(Date().timeIntervalSince(start) / 60))
    }
}

/// Name and seats of a table; a free table can be removed.
private struct TableEditor: View {
    @State var table: DiningTable
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var till = TillStore.shared

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $table.name)
                Stepper("\(table.seats) seats", value: $table.seats, in: 1...40)
                if till.tables.contains(where: { $0.id == table.id }) {
                    Section {
                        Button("Remove this table", role: .destructive) {
                            till.removeTable(table.id)
                            dismiss()
                        }
                        .disabled(till.tab(on: table.id) != nil)
                    } footer: {
                        if till.tab(on: table.id) != nil {
                            Text("This table has an order open. Take payment first.")
                        }
                    }
                }
            }
            .navigationTitle("Table")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        till.saveTable(table)
                        dismiss()
                    }
                    .disabled(table.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// The bill for a table: what it comes to, a tip on the card machine, and what each person pays if they split.
struct BillSheet: View {
    let total: Double
    let covers: Int
    let takePayment: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var percent = 0.0
    @State private var ways: Int

    init(total: Double, covers: Int, takePayment: @escaping (Double) -> Void) {
        self.total = total
        self.covers = covers
        self.takePayment = takePayment
        _ways = State(initialValue: max(1, covers))
    }

    private var tip: Double { Hospitality.tip(on: total, percent: percent) }

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("Bill", value: Money.format(total))
                Section {
                    Picker("Tip", selection: $percent) {
                        Text("None").tag(0.0)
                        Text("10%").tag(10.0)
                        Text("12.5%").tag(12.5)
                        Text("15%").tag(15.0)
                    }
                    .pickerStyle(.segmented)
                    if tip > 0 {
                        LabeledContent("Tip", value: Money.format(tip))
                        LabeledContent("Charge on the card machine") {
                            Text(Money.format(Hospitality.cardCharge(cardPart: total, tip: tip))).fontWeight(.bold)
                        }
                    }
                } header: {
                    Text("Tip")
                } footer: {
                    Text("A tip goes on the card machine on top of the bill. It's for the staff: it isn't counted as takings and is never refunded.")
                }
                Section {
                    Stepper("Split \(ways) ways", value: $ways, in: 1...30)
                    if ways > 1 {
                        let shares = Hospitality.splitEvenly(total, ways: ways)
                        ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                            LabeledContent(String(localized: "Person \(index + 1)"), value: Money.format(share))
                        }
                    }
                } header: {
                    Text("Split the bill")
                } footer: {
                    if ways > 1 {
                        Text("The shares add up exactly to the bill. Take each one as its own payment on the next screen.")
                    }
                }
            }
            .navigationTitle("Bill")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Take payment") {
                        takePayment(tip)
                        dismiss()
                    }
                }
            }
        }
    }
}
