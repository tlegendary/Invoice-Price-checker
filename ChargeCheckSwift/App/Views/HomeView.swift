import SwiftUI
import SwiftData
import ChargeCheckCore

/// The Home tab: where the business stands in five seconds, what needs attention, and a big Scan button.
struct HomeView: View {
    @Binding var tab: String

    @EnvironmentObject private var session: CheckSession
    @EnvironmentObject private var store: Store
    @Environment(\.modelContext) private var context
    @Query(sort: \StoredReport.savedAt, order: .reverse) private var reports: [StoredReport]
    @Query(sort: \StoredPrice.name) private var prices: [StoredPrice]
    @ObservedObject private var accounts = Accounts.shared
    @ObservedObject private var team = CloudTeam.shared
    @State private var search = ""
    @AppStorage(TillTab.key) private var tillTab = false
    /// "Scan an invoice": camera, camera roll or files.
    @State private var choosingSource = false
    @State private var showTill = false
    @ObservedObject private var till = TillStore.shared
    /// The cloud check opens the price rises with "-demoRises YES" (App Store screenshots).
    @State private var demoRises = UserDefaults.standard.bool(forKey: "demoRises")

    /// The shop being viewed; under "All shops" with several shops, the app's name (or a business name saved by an
    /// earlier version) – never one shop's name, which would look like only that shop is shown.
    private var title: String {
        let shop = LiveSettings.shared.shop
        if let name = Shops.name(shop), !shop.isEmpty { return name }
        if Shops.all.count > 1 {
            let business = UserDefaults.standard.string(forKey: SettingKey.business) ?? ""
            return business.isEmpty ? "ChargeCheck" : business
        }
        let name = Shops.reportName()
        return name.isEmpty ? "ChargeCheck" : name
    }

    /// Opens the Invoices tab, which opens the chosen picker (a free scan or an ad is still needed there).
    private func scan(from source: ScanSource) {
        tab = "invoices"
        session.scanRequest = source
    }

    /// The till: open it, with today's takings in this shop.
    private var tillSection: some View {
        let today = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: Date()))
        let shop = LiveSettings.shared.shop
        let sales = till.sales.filter { $0.at >= today && (shop.isEmpty || $0.shop == shop) }
        let summary = SaleMaths.summary(sales)
        return Section {
            GatedButton(feature: .till) {
                TillTab.firstUse()
                showTill = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "cart.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open the till").font(.headline)
                        Text(summary.sales == 0 ? String(localized: "No sales yet today")
                             : String(localized: "Today: \(Money.format(summary.takings)) from \(summary.sales) sales"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        }
    }

    var body: some View {
        NavigationStack {
            // the shop being viewed (or every shop)
            let all = reports.compactMap { $0.entry }
            let entries = accounts.inShop(all)
            let payments = accounts.shopPayments(all)
            let overview = OverviewMaths.make(entries: entries, payments: payments, trusted: accounts.trusted,
                                              creditDays: accounts.creditDays, currencies: accounts.currencies, main: Money.currency.code)
            List {
                if !search.trimmingCharacters(in: .whitespaces).isEmpty {
                    SearchResultsSections(results: Search.find(search, entries: Plans.visible(entries, tier: store.tier),
                                                               payments: team.isStaff ? [] : payments,
                                                               items: team.isStaff ? [] : prices.live.map { $0.item }))
                } else {
                    // the shop's day first, once the till is in use (staff don't see takings)
                    if !team.isStaff && store.allows(.till) && !till.sales.isEmpty {
                        TodaySection(items: prices.live.map { $0.item }, entries: reports.compactMap { $0.entry })
                    }
                    if !team.isStaff { owedSection(overview) }
                    if !(tillTab && store.allows(.till)) { tillSection }
                    scanSection
                    figuresSection(overview)
                    attentionSection(overview)
                    if !team.isStaff { leaksSection(overview) }
                    savingsSection(overview)
                }
            }
            .navigationTitle(title)
            .themedScreen()
            .shopSwitcher()
            .fullScreenCover(isPresented: $showTill) {
                TillView()
            }
            .confirmationDialog("Scan an invoice", isPresented: $choosingSource, titleVisibility: .visible) {
                if DocumentScanner.isAvailable {
                    Button("Camera") { scan(from: .camera) }
                }
                Button("Camera roll") { scan(from: .photos) }
                Button("Files (PDF or photo)") { scan(from: .files) }
                Button("Cancel", role: .cancel) {}
            }
            .searchable(text: $search, prompt: "Search invoices, suppliers, items, payments")
            .navigationDestination(for: ReportLink.self) { link in
                ReportDetailView(reportID: link.id)
            }
            .navigationDestination(for: String.self) { key in
                SupplierDetailView(key: key)
            }
            .navigationDestination(isPresented: $demoRises) {
                PriceRisesView(supplier: nil)
            }
        }
    }

    // MARK: - sections

    private func owedSection(_ o: Overview) -> some View {
        Section {
            Button {
                tab = "suppliers"
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Total outstanding")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Text(Money.format(o.owed))
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .foregroundStyle(.tint)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    VatLine(split: o.owedSplit)
                    Text(o.suppliersOwed == 0 ? String(localized: "You don't owe any supplier")
                         : o.suppliersOwed == 1 ? String(localized: "Owed to 1 supplier")
                         : String(localized: "Across \(o.suppliersOwed) suppliers"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ForEach(o.owedOther.keys.sorted(), id: \.self) { code in
                        Text(String(localized: "Also owed in \(code)") + ": " + Money.format(o.owedOther[code] ?? 0, code: code))
                            .font(.footnote.weight(.semibold))
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }

    private var scanSection: some View {
        Section {
            Button {
                choosingSource = true
            } label: {
                Label("Scan an invoice", systemImage: "doc.viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            let waiting = session.jobs.count
            if waiting > 0 {
                Button {
                    tab = "invoices"
                } label: {
                    Label(waiting == 1 ? String(localized: "1 scanned invoice open") : String(localized: "\(waiting) scanned invoices open"),
                          systemImage: "doc.text")
                }
            }
        }
    }

    private func figuresSection(_ o: Overview) -> some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                FigureTile(title: "Spent this month", value: Money.format(o.spentThisMonth),
                           note: o.invoicesThisMonth == 1 ? String(localized: "1 invoice") : String(localized: "\(o.invoicesThisMonth) invoices"),
                           colour: .primary)
                FigureTile(title: "Caught this month", value: Money.format(o.savedThisMonth.total),
                           note: String(localized: "overcharges + missing"), colour: .green)
                if !team.isStaff {
                    FigureTile(title: "Paid this week", value: Money.format(o.paidThisWeek), note: "", colour: .primary)
                    FigureTile(title: "Price rises", value: "\(o.risesThisMonth.count)",
                               note: o.risingSupplier.map { String(localized: "most at \($0)") } ?? String(localized: "this month"),
                               colour: o.risesThisMonth.isEmpty ? .primary : .orange)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private func attentionSection(_ o: Overview) -> some View {
        let extra = BudgetStore.shared.attention(entries: accounts.inShop(reports.compactMap { $0.entry }), items: prices.live.map { $0.item })
        let items = (o.attention + extra).filter { !team.isStaff || $0.kind == .notChecked }
        Section {
            if items.isEmpty {
                Label("Nothing needs your attention", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
            }
            ForEach(items) { item in
                if let locked = feature(for: item.kind), !store.allows(locked) {
                    LockedRow(feature: locked) { AttentionRow(item: item) }
                } else {
                    NavigationLink {
                        destination(item.kind)
                    } label: {
                        AttentionRow(item: item)
                    }
                }
            }
        } header: {
            Text("Needs attention")
        }
    }

    /// The plan feature an attention row opens, if it's locked behind one.
    private func feature(for kind: Attention.Kind) -> Feature? {
        switch kind {
        case .priceRises: return .priceRises
        case .overdue, .dueSoon: return .dueDates
        case .notChecked, .creditsLate, .duplicates, .overBudget, .dealsEnding: return nil
        }
    }

    @ViewBuilder
    private func destination(_ kind: Attention.Kind) -> some View {
        switch kind {
        case .duplicates: BilledTwiceView()
        case .notChecked: NotCheckedView()
        case .creditsLate: CreditsOwedView()
        case .overdue, .dueSoon: DuePaymentsView()
        case .priceRises: PriceRisesView(supplier: nil)
        case .overBudget: BudgetsView()
        case .dealsEnding: DealsEndingView()
        }
    }

    @ViewBuilder
    private func leaksSection(_ o: Overview) -> some View {
        if o.lostThisMonth > 0.005 || o.cheaperElsewhere > 0.005 {
            Section {
                if o.risesCost > 0.005 {
                    GatedLink(.priceRises) {
                        PriceRisesView(supplier: nil)
                    } label: {
                        LabeledContent("Price rises this month") {
                            Text(Money.format(o.risesCost)).foregroundStyle(.red)
                        }
                    }
                }
                if o.creditsOwed > 0.005 {
                    GatedLink(.moneyLeaks) {
                        CreditsOwedView()
                    } label: {
                        LabeledContent("Credits not back yet") {
                            Text(Money.format(o.creditsOwed)).foregroundStyle(.orange)
                        }
                    }
                }
                if o.cheaperElsewhere > 0.005 {
                    GatedLink(.cheaperElsewhere) {
                        SupplierTipsView(tips: Insights.supplierTips(accounts.inShop(reports.compactMap { $0.entry })))
                    } label: {
                        LabeledContent("Cheaper elsewhere, a month") {
                            Text(Money.format(o.cheaperElsewhere)).foregroundStyle(.green)
                        }
                    }
                }
            } header: {
                Label("Money leaks", systemImage: "drop.triangle")
            } footer: {
                if o.lostThisMonth > 0.005 {
                    Text("You may have lost \(Money.format(o.lostThisMonth)) this month through price rises and credits that haven't come back.")
                }
            }
        }
    }

    private func savingsSection(_ o: Overview) -> some View {
        Section {
            GatedLink(.moneyLeaks) {
                SavingsView()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ChargeCheck has caught")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(Money.format(o.savedAllTime.total))
                        .font(.title2.weight(.heavy))
                        .foregroundStyle(.green)
                    Text(o.savedAllTime.invoices == 1 ? String(localized: "on 1 invoice, since you started")
                         : String(localized: "on \(o.savedAllTime.invoices) invoices, since you started"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if o.savedThisMonth.total > 0.005 {
                        MonthRecovered(month: o.savedThisMonth)
                            .padding(.top, 6)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Label("Money protected", systemImage: "shield.lefthalf.filled")
        }
    }
}

/// A figure in the Home grid.
struct FigureTile: View {
    let title: LocalizedStringKey
    let value: String
    let note: String
    let colour: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // two lines, not cut off: German and French labels are long, and Larger Text must still fit
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(.title3.weight(.bold))
                .foregroundStyle(colour)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(note.isEmpty ? " " : note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(DS.pad)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.corner))
        .accessibilityElement(children: .combine)
    }
}

struct AttentionRow: View {
    let item: Attention

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(colour)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if item.amount > 0.005 {
                    Text(Money.format(item.amount))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var icon: String {
        switch item.kind {
        case .duplicates: return "doc.on.doc.fill"
        case .notChecked: return "exclamationmark.magnifyingglass"
        case .creditsLate: return "hourglass"
        case .overdue: return "exclamationmark.circle.fill"
        case .dueSoon: return "calendar.badge.clock"
        case .priceRises: return "arrow.up.right"
        case .overBudget: return "gauge.with.dots.needle.67percent"
        case .dealsEnding: return "calendar.badge.exclamationmark"
        }
    }

    private var colour: Color {
        switch item.kind {
        case .overdue, .duplicates: return .red
        case .priceRises, .creditsLate, .notChecked, .overBudget, .dealsEnding: return .orange
        case .dueSoon: return .blue
        }
    }

    private var title: String {
        let n = item.count
        switch item.kind {
        case .duplicates:
            return n == 1 ? String(localized: "1 invoice billed twice") : String(localized: "\(n) invoices billed twice")
        case .notChecked:
            return n == 1 ? String(localized: "1 invoice not fully checked") : String(localized: "\(n) invoices not fully checked")
        case .creditsLate:
            return n == 1 ? String(localized: "1 credit not back after 2 weeks") : String(localized: "\(n) credits not back after 2 weeks")
        case .overdue:
            return n == 1 ? String(localized: "1 invoice overdue") : String(localized: "\(n) invoices overdue")
        case .dueSoon:
            return n == 1 ? String(localized: "1 invoice due in the next 7 days") : String(localized: "\(n) invoices due in the next 7 days")
        case .priceRises:
            return n == 1 ? String(localized: "1 price rise this month") : String(localized: "\(n) price rises this month")
        case .overBudget:
            return n == 1 ? String(localized: "1 budget nearly used this month") : String(localized: "\(n) budgets nearly used this month")
        case .dealsEnding:
            return n == 1 ? String(localized: "1 supplier's agreed prices end soon") : String(localized: "\(n) suppliers' agreed prices end soon")
        }
    }
}

// MARK: - lists the Home screen opens

/// Invoices a supplier billed twice (flagged when they were scanned), not paid yet.
struct BilledTwiceView: View {
    @Query(sort: \StoredReport.savedAt, order: .reverse) private var reports: [StoredReport]

    var body: some View {
        let list = Accounts.shared.inShop(reports.compactMap { $0.entry }).filter { $0.duplicateOf != nil && $0.paid == nil }
        List {
            if list.isEmpty {
                ContentUnavailableView("No invoices billed twice", systemImage: "checkmark.seal")
            }
            Section {
                ForEach(list) { entry in
                    NavigationLink(value: ReportLink(id: entry.id)) {
                        ReportRow(entry: entry)
                    }
                }
            } footer: {
                if !list.isEmpty {
                    Text("When these were scanned you said the supplier had already billed the same invoice. Ask them to cancel one, then delete it or remove the warning.")
                }
            }
        }
        .navigationTitle("Billed twice")
        .themedScreen()
    }
}

/// Saved invoices that weren't fully checked.
struct NotCheckedView: View {
    @Query(sort: \StoredReport.savedAt, order: .reverse) private var reports: [StoredReport]

    var body: some View {
        let list = Accounts.shared.inShop(reports.compactMap { $0.entry }).filter { !$0.verified && !$0.totalOnly }
        List {
            if list.isEmpty {
                ContentUnavailableView("Every invoice is checked", systemImage: "checkmark.seal")
            }
            Section {
                ForEach(list) { entry in
                    NavigationLink(value: ReportLink(id: entry.id)) {
                        ReportRow(entry: entry)
                    }
                }
            } footer: {
                if !list.isEmpty {
                    Text("These were saved before every line was matched to your prices. Open one to see its lines.")
                }
            }
        }
        .navigationTitle("Not fully checked")
        .themedScreen()
    }
}

/// Credits asked for that haven't arrived yet, oldest first.
struct CreditsOwedView: View {
    @Query(sort: \StoredReport.savedAt) private var reports: [StoredReport]
    @Environment(\.modelContext) private var context
    @State private var writeOff: HistoryEntry?

    var body: some View {
        let list = Accounts.shared.inShop(reports.compactMap { $0.entry }).filter { $0.credit?.isOwed ?? false }
        List {
            if list.isEmpty {
                ContentUnavailableView("No credits owed", systemImage: "checkmark.seal")
            }
            ForEach(list) { entry in
                NavigationLink(value: ReportLink(id: entry.id)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.supplier.isEmpty ? L("Invoice") : entry.supplier)
                                .font(.subheadline.weight(.semibold))
                            Text(askedText(entry))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Money.format(entry.credit?.amount ?? 0, supplier: entry.supplier))
                            .fontWeight(.semibold)
                            .foregroundStyle(.orange)
                    }
                }
                .swipeActions(edge: .trailing) {
                    if !CloudTeam.shared.isStaff {
                        Button("Write off") { writeOff = entry }
                            .tint(.gray)
                    }
                }
            }
        }
        .navigationTitle("Credits owed")
        .themedScreen()
        .confirmationDialog("Write off this credit?", isPresented: Binding(get: { writeOff != nil }, set: { if !$0 { writeOff = nil } }),
                            titleVisibility: .visible, presenting: writeOff) { entry in
            Button("Write it off", role: .destructive) {
                let amount = entry.credit?.amount ?? 0
                AppData.updateReports([entry.id], context: context) { saved in
                    saved.credit = CreditInfo(status: CreditInfo.writtenOff, amount: amount, at: entry.credit?.at)
                }
                CreditReminder.cancel(for: entry.id)
                Records.shared.log(.creditCleared, RecordKeeping.subject(entry) + " · " + String(localized: "written off"), amount: amount)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("For a credit the supplier won't give. It stops being chased and isn't counted as money won back. You can undo it on the invoice.")
        }
    }

    private func askedText(_ entry: HistoryEntry) -> String {
        var parts: [String] = []
        if !entry.invNo.isEmpty { parts.append("#" + entry.invNo) }
        if let at = entry.credit?.at { parts.append(String(localized: "asked \(PayDates.show(at))")) }
        return parts.joined(separator: " · ")
    }
}

/// Unpaid invoices of suppliers with a credit period: overdue, due this week, later.
struct DuePaymentsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \StoredReport.savedAt, order: .reverse) private var reports: [StoredReport]
    @ObservedObject private var accounts = Accounts.shared

    var body: some View {
        let all = reports.compactMap { $0.entry }
        let accountsList = SupplierAccounts.accounts(entries: accounts.inShop(all), payments: accounts.shopPayments(all),
                                                     trusted: accounts.trusted)
        let due = DueDates.open(accounts: accountsList, creditDays: accounts.creditDays)
        let homeDue = due.filter { accounts.otherCurrency($0.supplier) == nil }
        let overdue = due.filter { $0.daysLeft < 0 }
        let week = due.filter { $0.daysLeft >= 0 && $0.daysLeft <= 7 }
        let later = due.filter { $0.daysLeft > 7 }
        List {
            if due.isEmpty {
                ContentUnavailableView {
                    Label("No due dates", systemImage: "calendar")
                } description: {
                    Text("Open a supplier and set “Pay within” to see when each of their invoices is due.")
                }
            } else {
                Section {
                    LabeledContent("Needed in the next 7 days") {
                        Text(Money.format(DueDates.cashNeeded(homeDue)))
                            .font(.title3.weight(.heavy))
                            .foregroundStyle(.tint)
                    }
                } footer: {
                    Text(homeDue.count == due.count ? "Overdue invoices are included." : "Overdue invoices are included. Suppliers who invoice in another currency are listed below but not added in.")
                }
            }
            dueSection("Overdue", overdue)
            dueSection("Due in the next 7 days", week)
            dueSection("Later", later)
        }
        .navigationTitle("Payments due")
        .themedScreen()
    }

    @ViewBuilder
    private func dueSection(_ title: LocalizedStringKey, _ rows: [DueInvoice]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in
                    NavigationLink(value: ReportLink(id: row.entry.id)) {
                        DueRow(row: row)
                    }
                }
            }
        }
    }
}

struct DueRow: View {
    let row: DueInvoice

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.supplier + (row.entry.invNo.isEmpty ? "" : "  #" + row.entry.invNo))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(Self.when(row))
                    .font(.footnote)
                    .foregroundStyle(row.daysLeft < 0 ? Color.red : Color.secondary)
            }
            Spacer(minLength: 8)
            Text(Money.format(row.amount, supplier: row.supplier))
                .fontWeight(.semibold)
        }
    }

    static func when(_ row: DueInvoice) -> String {
        let day = PayDates.show(row.dueDate)
        switch row.daysLeft {
        case ..<(-1): return String(localized: "due \(day) · \(-row.daysLeft) days late")
        case -1: return String(localized: "due \(day) · 1 day late")
        case 0: return String(localized: "due today")
        case 1: return String(localized: "due tomorrow")
        default: return String(localized: "due \(day) · in \(row.daysLeft) days")
        }
    }
}

/// How much ChargeCheck has caught, this month and since the start.
struct SavingsView: View {
    @Query(sort: \StoredReport.savedAt, order: .reverse) private var reports: [StoredReport]
    @ObservedObject private var accounts = Accounts.shared

    var body: some View {
        let all = reports.compactMap { $0.entry }
        let entries = accounts.inShop(all)
        let o = OverviewMaths.make(entries: entries, payments: accounts.shopPayments(all), trusted: accounts.trusted,
                                   currencies: accounts.currencies, main: Money.currency.code)
        let rises = Insights.priceRises(entries)
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Money.format(o.savedAllTime.total))
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .foregroundStyle(.green)
                    Text("caught on your invoices since you started")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            savings("This month", o.savedThisMonth)
            savings("Since you started", o.savedAllTime)
            // what happened to the credits asked for (main currency only: amounts are never mixed)
            let main = entries.filter { ($0.currency ?? accounts.currency(for: $0.supplier).code) == Money.currency.code }
            let owed = ReportMaths.creditsOwed(main), got = ReportMaths.creditsReceived(main), lost = ReportMaths.creditsWrittenOff(main)
            if owed.count + got.count + lost.count > 0 {
                Section {
                    LabeledContent("Received", value: Money.format(got.amount))
                    NavigationLink {
                        CreditsOwedView()
                    } label: {
                        LabeledContent("Still owed (\(owed.count))", value: Money.format(owed.amount))
                    }
                    if lost.count > 0 {
                        LabeledContent("Written off (\(lost.count))", value: Money.format(lost.amount))
                    }
                } header: {
                    Text("Credits you asked for")
                } footer: {
                    Text("Only credits received count as money won back. Written off: the supplier wouldn't credit it.")
                }
            }
            Section {
                LabeledContent("Price rises spotted", value: "\(rises.count)")
                if o.cheaperElsewhere > 0.005 {
                    LabeledContent("Cheaper elsewhere, a month", value: Money.format(o.cheaperElsewhere))
                }
            } footer: {
                Text("Found: overcharges and missing goods taken off what you pay or asked back from the supplier. Credits received: money suppliers have actually sent back. Cheaper elsewhere is an estimate, not money saved.")
                    + Text(" ") + Text("Secured: the invoice was paid at the lower amount, or the credit arrived. Still to secure: not paid yet, or the credit hasn't come.")
            }
        }
        .navigationTitle("Money protected")
        .themedScreen()
    }

    private func savings(_ title: LocalizedStringKey, _ s: Savings) -> some View {
        Section(title) {
            LabeledContent("Overcharges caught", value: Money.format(s.overcharges))
            LabeledContent("Missing goods taken off", value: Money.format(s.missing))
            LabeledContent("Credits received", value: Money.format(s.creditsReceived))
            LabeledContent("Invoices with a problem", value: "\(s.invoices)")
            if s.total > 0.005 {
                LabeledContent("Secured", value: Money.format(s.secured))
                LabeledContent("Still to secure", value: Money.format(s.pending))
                if s.writtenOff > 0.005 { LabeledContent("Written off", value: Money.format(s.writtenOff)) }
            }
        }
    }
}

/// This month on the Home card: what was caught, and how much of it is money you've actually kept.
struct MonthRecovered: View {
    let month: Savings

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            figure("This month", month.total, .primary)
            figure("Secured", month.secured, .green)
            if month.pending > 0.005 { figure("Still to secure", month.pending, .orange) }
        }
        .accessibilityElement(children: .combine)
    }

    private func figure(_ title: LocalizedStringKey, _ value: Double, _ colour: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Money.format(value)).font(.subheadline.weight(.semibold)).foregroundStyle(colour).monospacedDigit()
        }
    }
}
