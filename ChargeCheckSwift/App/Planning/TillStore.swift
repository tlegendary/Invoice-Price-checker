import Foundation
import CryptoKit
import SwiftData
import UserNotifications
import ChargeCheckCore

/// The till's sales, cash, stock counts, batches, customers and staff hours.
///
/// Several tills: every device is a till with a letter (A, B…) and writes only its own files
/// ("Sales 2026-11 ~B.json", "Cash ~B.json"…) in Files › ChargeCheck › Till, copied to iCloud after every change.
/// The other tills read them every half minute while the till is open, so stock, customers and gift cards are the
/// same on every till, and one till can never overwrite another's sales. Files from before tills had letters are
/// read and kept as they are. Each till has its own cash drawer, float and end of day.
@MainActor
final class TillStore: ObservableObject {
    static let shared = TillStore()
    static let countsKey = "till.counts.v1"
    static let numberKey = "till.number"
    static let alertedKey = "till.lowAlerted"
    static let codeKey = "till.code"
    static let mainKey = "till.extra"
    static let productsKey = "till.productsApplied"
    static let folder = "Till/Sales"
    static let tillFolder = "Till"

    @Published private(set) var sales: [Sale] = []
    @Published private(set) var counts: [StockCount] = []
    @Published private(set) var cash: [CashEvent] = []
    @Published private(set) var days: [DayReport] = []
    @Published private(set) var cashiers: [Cashier] = []
    @Published private(set) var parked: [ParkedSale] = []
    @Published private(set) var batches: [StockBatch] = []
    @Published private(set) var customers: [Customer] = []
    /// Stock sent between shops, from every till (arrived ones carry what came).
    @Published private(set) var transfers: [StockTransfer] = []
    private var ownTransfers: [StockTransfer] = []
    /// Every recipe version from every till (a change is a new version, never an edit).
    @Published private(set) var recipes: [Recipe] = []
    private var ownRecipes: [Recipe] = []
    @Published private(set) var clock: [ClockEvent] = []
    @Published private(set) var layaways: [Layaway] = []
    /// Training: sales, refunds and cash aren't saved, and stock doesn't change (new staff practise on the real till).
    @Published var training = UserDefaults.standard.bool(forKey: "till.training") {
        didSet { UserDefaults.standard.set(training, forKey: "till.training") }
    }
    @Published var receipt = ReceiptSettings()
    @Published var options = TillOptions()
    /// Who's serving now (nil: nobody signed in, or the till has no cashiers).
    @Published var cashier: Cashier?
    /// Every till seen in the files (this one included).
    @Published private(set) var tills: Set<String> = []
    @Published private(set) var lastSync: Date?

    /// This till's letter.
    private(set) var code: String
    private var ownCounts: [StockCount] = []
    private var ownBatches: [StockBatch] = []
    private var ownCustomers: [Customer] = []
    private var ownClock: [ClockEvent] = []
    private var ownLayaways: [Layaway] = []
    private var settingsUpdated = ""

    /// Another iPhone or iPad uses this till's letter too (found when the tills compare notes).
    @Published private(set) var clash = false

    private init() {
        code = UserDefaults.standard.string(forKey: Self.codeKey) ?? ""
        load()
        loadExtras()
        if !code.isEmpty { tills.insert(code) }
    }

    /// This device, for telling two tills with the same letter apart.
    private static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: "till.device") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "till.device")
        return id
    }

    /// Gives this till its letter the first time it's needed: after looking at the other tills' files, so a new
    /// iPhone doesn't take a letter that's already used.
    func ensureCode() {
        guard code.isEmpty else { return }
        code = TillSync.nextCode(taken: tills)
        UserDefaults.standard.set(code, forKey: Self.codeKey)
        tills.insert(code)
        writeIdentity()
    }

    private func writeIdentity() {
        save(TillIdentity(device: Self.deviceID, at: Self.now()), name: own("Till"))
    }

    /// Nothing has been saved under this till's letter yet.
    var canRename: Bool {
        !sales.contains { $0.till == code } && !cash.contains { $0.till == code } && !days.contains { $0.till == code }
            && ownCounts.isEmpty && ownBatches.isEmpty && ownCustomers.isEmpty && ownClock.isEmpty && ownLayaways.isEmpty
    }

    /// More than one till sells: receipts show the till's letter, and each drawer has its own end of day.
    var severalTills: Bool { tills.count > 1 }

    /// An extra till gets its products from the main iPhone (it doesn't keep its own price list).
    var isExtraTill: Bool {
        get { UserDefaults.standard.bool(forKey: Self.mainKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.mainKey)
            objectWillChange.send()
        }
    }

    /// Renames this till (its letter): only before anything is saved under it, so nothing is left behind.
    func rename(_ new: String) -> Bool {
        let clean = new.uppercased().filter { ($0.isLetter && $0.isASCII) || $0.isNumber }
        guard !clean.isEmpty, clean.count <= 3, !tills.contains(clean) || clean == code, canRename else { return false }
        tills.remove(code)
        code = clean
        tills.insert(code)
        UserDefaults.standard.set(code, forKey: Self.codeKey)
        clash = false
        writeIdentity()
        return true
    }

    private func own(_ base: String) -> String { TillSync.fileName(base, till: code) }

    // MARK: files

    private static var salesDirectory: URL? { AppFiles.documents?.appendingPathComponent(folder, isDirectory: true) }
    private static var tillDirectory: URL? { AppFiles.documents?.appendingPathComponent(tillFolder, isDirectory: true) }

    private func load() {
        guard let directory = Self.salesDirectory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        var lists: [[Sale]] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            if let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
               let month = try? JSONDecoder().decode([Sale].self, from: data) {
                lists.append(month)
                if let till = TillSync.till(ofFile: name) { tills.insert(till) }
            }
        }
        sales = TillSync.merge(lists)
    }

    /// Every file of a kind in the Till folder: "Cash.json" (from before tills had letters) and "Cash ~A.json"…
    private func group<T: Decodable>(_ base: String, as: T.Type) -> [(till: String?, value: T)] {
        guard let directory = Self.tillDirectory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.sorted().compactMap { name -> (till: String?, value: T)? in
            guard name == base + ".json" || name.hasPrefix(base + " ~"), name.hasSuffix(".json"),
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let value = try? JSONDecoder().decode(T.self, from: data) else { return nil }
            return (TillSync.till(ofFile: name), value)
        }
    }

    private func loadExtras() {
        let cashFiles = group("Cash", as: [CashEvent].self)
        cash = TillSync.mergeIDs(cashFiles.map { $0.value })
        days = TillSync.mergeIDs(group("Days", as: [DayReport].self).map { $0.value })
        let countFiles = group("Counts", as: [StockCount].self)
        ownCounts = countFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        var countLists = countFiles.map { $0.value }
        if let data = UserDefaults.standard.data(forKey: Self.countsKey), let saved = try? JSONDecoder().decode([StockCount].self, from: data) {
            countLists.append(saved)
        }
        counts = TillSync.mergeCounts(countLists)
        let batchFiles = group("Batches", as: [StockBatch].self)
        ownBatches = batchFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        batches = TillSync.mergeIDs(batchFiles.map { $0.value })
        let transferFiles = group("Transfers", as: [StockTransfer].self)
        ownTransfers = transferFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        transfers = Transfers.merge(transferFiles.map { $0.value })
        let recipeFiles = group("Recipes", as: [Recipe].self)
        ownRecipes = recipeFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        recipes = TillSync.mergeIDs(recipeFiles.map { $0.value })
        let customerFiles = group("Customers", as: [Customer].self)
        ownCustomers = customerFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        customers = Self.latest(customerFiles.map { $0.value })
        let layawayFiles = group("Layaways", as: [Layaway].self)
        ownLayaways = layawayFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        layaways = Layaways.merge(layawayFiles.map { $0.value })
        let clockFiles = group("Clock", as: [ClockEvent].self)
        ownClock = clockFiles.first { $0.till == code && !code.isEmpty }?.value ?? []
        clock = TillSync.mergeIDs(clockFiles.map { $0.value })
        var seen: [String?] = cashFiles.map { $0.till } + countFiles.map { $0.till } + batchFiles.map { $0.till }
        seen += customerFiles.map { $0.till } + clockFiles.map { $0.till }
        seen += group("Till", as: TillIdentity.self).map { $0.till }
        for till in seen.compactMap({ $0 }) { tills.insert(till) }
        if let settings = group("Settings", as: TillSettingsFile.self).first(where: { $0.till == nil })?.value {
            cashiers = settings.cashiers
            receipt = settings.receipt
            options = settings.options ?? TillOptions()
            settingsUpdated = settings.updated ?? ""
        }
        if let data = UserDefaults.standard.data(forKey: "till.parked"), let list = try? JSONDecoder().decode([ParkedSale].self, from: data) {
            parked = list
        }
        mergeTablesFromTills()
    }

    /// The same customer edited on two tills: the latest edit wins.
    private static func latest(_ lists: [[Customer]]) -> [Customer] {
        var best: [String: Customer] = [:]
        for list in lists {
            for customer in list where (best[customer.id]?.at ?? "") <= customer.at { best[customer.id] = customer }
        }
        return best.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    private func save<T: Encodable>(_ value: T, name: String) {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            SaveWatch.failed(.phone, Self.tillFolder + "/" + name, error)
            return
        }
        AppFiles.write(data, folder: Self.tillFolder, name: name)
        if CloudFolder.isOn {
            CloudOutbox.send(data, folder: TillStore.tillFolder, name: name)
        }
    }

    /// Writes this till's sales of that month, on the phone, then to iCloud in the background.
    private func store(month iso: String) {
        let prefix = String(iso.prefix(7))
        let list = sales.filter { $0.at.hasPrefix(prefix) && $0.till == code }.sorted { $0.at < $1.at }
        guard let data = try? JSONEncoder().encode(list) else { return }
        let name = own("Sales " + prefix)
        AppFiles.write(data, folder: Self.folder, name: name)
        if CloudFolder.isOn {
            CloudOutbox.send(data, folder: Self.folder, name: name)
        }
    }

    // MARK: keeping the tills in step

    enum FileProblem: Error, CustomStringConvertible {
        case unsafe(String)
        var description: String {
            switch self {
            case .unsafe(let name):
                return "\(name) from iCloud was damaged or missing sales this till had. The good copy was kept; the other is in Quarantine."
            }
        }
    }

    private static func stamp() -> String { ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-") }

    /// Reads the other tills' files from iCloud (this month's and last month's sales; `full`: every month), and on an
    /// extra till the products from the main iPhone. The main iPhone puts its products there for them.
    private var syncing = false

    func sync(context: ModelContext, full: Bool = false) async {
        guard CloudFolder.isOn, !syncing else { return }
        syncing = true
        defer { syncing = false }
        let me = code
        let months: [String]? = full ? nil : {
            let now = Date()
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM"
            return [f.string(from: now), f.string(from: now.addingTimeInterval(-32 * 86_400))]
        }()
        if !isExtraTill { publishProducts(context) }
        let before = Set(sales.map(\.id))
        let (salesFiles, tillFiles) = await Task.detached(priority: .utility) { () -> ([(name: String, data: Data)], [(name: String, data: Data)]) in
            let s = CloudFolder.readAll(folder: TillStore.folder) { name in
                TillSync.till(ofFile: name) != me && (months.map { list in list.contains { name.hasPrefix("Sales " + $0) } } ?? true)
            }
            let t = CloudFolder.readAll(folder: TillStore.tillFolder) { name in TillSync.till(ofFile: name) != me || name == "Till ~" + me + ".json" }
            return (s, t)
        }.value
        if !me.isEmpty, let mine = tillFiles.first(where: { $0.name == "Till ~" + me + ".json" }),
           let identity = try? JSONDecoder().decode(TillIdentity.self, from: mine.data) {
            clash = identity.device != Self.deviceID
        }
        // only what's new: reading every month again every half minute would freeze a till with a long history
        var changed = false
        for file in salesFiles where Self.differs(file.data, folder: Self.folder, name: file.name) {
            // never take a damaged copy, or one that lost sales we had, over the good one here: set it aside
            let old = AppFiles.url(forRelativePath: Self.folder + "/" + file.name).flatMap { try? Data(contentsOf: $0) }
            switch FileCheck.sales(new: file.data, old: old) {
            case .ok:
                AppFiles.write(file.data, folder: Self.folder, name: file.name)
                SaveWatch.saved(.icloud, String(localized: "Sales from another till") + " · " + file.name)
                changed = true
            case .damaged, .shrank:
                AppFiles.write(file.data, folder: "Quarantine", name: Self.stamp() + " " + file.name)
                SaveWatch.failed(.icloud, String(localized: "Sales from another till") + " · " + file.name,
                                 FileProblem.unsafe(file.name))
            }
        }
        for file in tillFiles where !(file.name == "Till ~" + me + ".json") {
            if file.name != "Products.json" && !Self.differs(file.data, folder: Self.tillFolder, name: file.name) { continue }
            if file.name == "Settings.json" {
                // the newer settings win
                guard let theirs = try? JSONDecoder().decode(TillSettingsFile.self, from: file.data), (theirs.updated ?? "") > settingsUpdated else { continue }
            }
            if file.name == "Products.json" {
                if isExtraTill { applyProducts(file.data, context: context) }
                continue
            }
            AppFiles.write(file.data, folder: Self.tillFolder, name: file.name)
            changed = true
        }
        if changed {
            load()
            loadExtras()
        }
        ensureCode()
        lastSync = Date()
        // the main iPhone drafts the orders for what the other tills sold
        if !isExtraTill {
            let fresh = sales.filter { !before.contains($0.id) && $0.till != code }
            for shop in Set(fresh.map(\.shop)) {
                checkLowStock(shop: shop, items: fresh.filter { $0.shop == shop }.flatMap { $0.lines.compactMap(\.itemID) }, context: context)
            }
        }
    }

    /// The copy on this device isn't the same as this one from iCloud.
    private static func differs(_ data: Data, folder: String, name: String) -> Bool {
        guard let url = AppFiles.documents?.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name),
              let local = try? Data(contentsOf: url) else { return true }
        return local != data
    }

    /// The main iPhone's price list, for the extra tills (only when it changed).
    private func publishProducts(_ context: ModelContext) {
        let items = AppData.items(context)
        guard !items.isEmpty, let data = try? JSONEncoder().encode(items) else { return }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard UserDefaults.standard.string(forKey: "till.productsPublished") != hash else { return }
        UserDefaults.standard.set(hash, forKey: "till.productsPublished")
        if CloudFolder.isOn {
            CloudOutbox.send(data, folder: TillStore.tillFolder, name: "Products.json")
        }
    }

    private func applyProducts(_ data: Data, context: ModelContext) {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard UserDefaults.standard.string(forKey: Self.productsKey) != hash,
              let items = try? JSONDecoder().decode([PriceItem].self, from: data), !items.isEmpty else { return }
        for item in items { AppData.save(item, in: context, logged: false) }
        context.saveOrReport()
        UserDefaults.standard.set(hash, forKey: Self.productsKey)
    }

    // MARK: sales

    var nextNumber: Int { UserDefaults.standard.integer(forKey: Self.numberKey) + 1 }

    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    @discardableResult
    func record(lines: [SaleLine], shop: String, payment: PaymentKind, tendered: Double?, split: [SalePayment]? = nil,
                customer: String? = nil, approvedBy: String? = nil, voucher: String? = nil, tip: Double? = nil,
                context: ModelContext) -> Sale {
        if training {
            // practice: nothing is saved, nothing comes off stock, no receipt number is used
            var practice = Sale(number: 0, shop: shop, at: Self.now(), lines: lines, payment: payment, tendered: tendered,
                                cashier: cashier?.name, split: split, till: "T", customer: customer, approvedBy: approvedBy)
            practice.voucher = voucher
            practice.tip = tip
            return practice
        }
        ensureCode()
        let number = nextNumber
        UserDefaults.standard.set(number, forKey: Self.numberKey)
        let sale = Sale(number: number, shop: shop, at: Self.now(), lines: lines, payment: payment, tendered: tendered,
                        cashier: cashier?.name, split: split, till: code, customer: customer, approvedBy: approvedBy)
        var recorded = sale
        recorded.voucher = voucher
        recorded.tip = (tip ?? 0) > 0.004 ? tip : nil
        return keep(recorded, shop: shop, lines: lines, approvedBy: approvedBy, context: context)
    }

    private func keep(_ sale: Sale, shop: String, lines: [SaleLine], approvedBy: String?, context: ModelContext) -> Sale {
        sales.insert(sale, at: 0)
        store(month: sale.at)
        TillTab.firstUse()
        if !isExtraTill { checkLowStock(shop: shop, items: lines.compactMap(\.itemID), context: context) }
        if let approvedBy { Records.shared.log(.tillApproved, String(localized: "Sale #\(sale.receiptNumber) · \(approvedBy)"), amount: sale.total) }
        return sale
    }

    /// Refunds what's given (line id → how many), or everything still refundable.
    /// `toCredit`: the money goes on the customer's account as store credit instead of back to them.
    func refund(_ sale: Sale, quantities: [String: Double]? = nil, approvedBy: String? = nil, toCredit: Bool = false,
                context: ModelContext) -> Sale? {
        guard sale.refundOf == nil, !training else { return nil }
        // the store decides, not the screen: the person signed in may, or a manager has just said yes
        guard let allowed = authorize(.refund) else { return nil }
        let approvedBy = allowed.by
        let wanted = refundWanted(sale, quantities)
        guard !wanted.isEmpty else { return nil }
        ensureCode()
        let number = nextNumber
        UserDefaults.standard.set(number, forKey: Self.numberKey)
        var refund = SaleMaths.refund(of: sale, quantities: wanted, number: number, at: Self.now(), cashier: cashier?.name,
                                      earlier: sales.filter { $0.refundOf == sale.id })
        // a card refund on a separate card machine: who did it (they give it back on the machine)
        if let parts = refund.split {
            refund.split = parts.map { part in
                var part = part
                if part.kind == .card { part.confirmedBy = cashier?.name ?? String(localized: "Owner") }
                return part
            }
        }
        // a sale paid (partly) by an exchange: that share goes back the way the items brought back were paid
        if let parts = refund.split, parts.contains(where: { $0.kind == .exchange }) {
            refund.split = Exchanges.resolve(parts, sales: sales)
            refund.payment = refund.split?.max { abs($0.amount) < abs($1.amount) }?.kind ?? .cash
        }
        refund.till = code
        refund.approvedBy = approvedBy
        if toCredit, let customer = sale.customer {
            refund.payment = .tab
            refund.split = [SalePayment(kind: .tab, amount: refund.total, ref: customer)]
        }
        sales.insert(refund, at: 0)
        store(month: refund.at)
        Records.shared.log(.tillRefund, String(localized: "Refund #\(refund.receiptNumber) of sale #\(sale.receiptNumber)")
                           + (approvedBy.map { " · " + $0 } ?? ""), amount: refund.total)
        return refund
    }

    /// What to take back: line id → how many (everything still refundable when nil), never more than is left.
    private func refundWanted(_ sale: Sale, _ quantities: [String: Double]?) -> [String: Double] {
        let left = SaleMaths.refundable(sale, refunds: sales.filter { $0.refundOf == sale.id })
        return (quantities ?? left).compactMapValues { qty -> Double? in qty > 0 ? qty : nil }
            .reduce(into: [String: Double]()) { out, pair in out[pair.key] = min(pair.value, left[pair.key] ?? 0) }
            .filter { $0.value > 0 }
    }

    /// What the items brought back for an exchange are worth (what a refund of them would give back).
    func exchangeCredit(_ sale: Sale, quantities: [String: Double]?) -> Double {
        Exchanges.credit(sale, quantities: refundWanted(sale, quantities), earlier: sales.filter { $0.refundOf == sale.id })
    }

    /// An exchange in one go: the items brought back are refunded and their value pays for the new sale (the `.exchange`
    /// part of `split`). The customer pays any difference in `split`, or gets it back the way they first paid (or on
    /// their account with `toCredit`). Both are recorded together or not at all. nil: not allowed, or the receipt has
    /// changed since (another till refunded some of it), so the cashier starts again.
    func exchange(_ start: ExchangeStart, lines: [SaleLine], shop: String, payment: PaymentKind, tendered: Double?,
                  split: [SalePayment], customer: String?, approvedBy: String?, voucher: String?,
                  context: ModelContext) -> (refund: Sale, sale: Sale)? {
        guard start.sale.refundOf == nil, !training else { return nil }
        guard let allowed = authorize(.refund) else { return nil }
        let wanted = refundWanted(start.sale, start.quantities)
        guard !wanted.isEmpty else { return nil }
        let earlier = sales.filter { $0.refundOf == start.sale.id }
        let credit = Exchanges.credit(start.sale, quantities: wanted, earlier: earlier)
        let used = split.filter { $0.kind == .exchange }.pennySum(\.amount)
        guard used.isFinite, used <= credit + 0.004, abs(credit - start.credit) < 0.005 else { return nil }
        ensureCode()
        let number = nextNumber
        UserDefaults.standard.set(number, forKey: Self.numberKey)
        let refundID = UUID().uuidString
        let parts = split.map { part -> SalePayment in
            var part = part
            if part.kind == .exchange { part.ref = refundID }
            return part
        }
        let sale = record(lines: lines, shop: shop, payment: payment, tendered: tendered, split: parts, customer: customer,
                          approvedBy: approvedBy, voucher: voucher, context: context)
        var refund = Exchanges.refund(of: start.sale, quantities: wanted, number: number, at: Self.now(), cashier: cashier?.name,
                                      earlier: earlier, newSale: sale.id, used: used,
                                      toAccount: start.toCredit ? start.sale.customer : nil, id: refundID)
        if let parts = refund.split {
            refund.split = parts.map { part in
                var part = part
                if part.kind == .card { part.confirmedBy = cashier?.name ?? String(localized: "Owner") }
                return part
            }
        }
        refund.till = code
        refund.approvedBy = allowed.by
        sales.insert(refund, at: 0)
        store(month: refund.at)
        Records.shared.log(.tillRefund, String(localized: "Exchange: refund #\(refund.receiptNumber) of sale #\(start.sale.receiptNumber) for sale #\(sale.receiptNumber)")
                           + (allowed.by.map { " · " + $0 } ?? ""), amount: refund.total)
        return (refund, sale)
    }

    /// Everything on it has been refunded.
    func isRefunded(_ sale: Sale) -> Bool {
        sales.contains { $0.refundOf == sale.id } && SaleMaths.refundable(sale, refunds: sales.filter { $0.refundOf == sale.id }).isEmpty
    }

    func refundable(_ sale: Sale) -> [String: Double] {
        SaleMaths.refundable(sale, refunds: sales.filter { $0.refundOf == sale.id })
    }

    /// The receipt number as people see it: with the till's letter when there's more than one till.
    func number(_ sale: Sale) -> String { severalTills ? sale.receiptNumber : "\(sale.number)" }

    // MARK: cash, end of day (this till's drawer)

    func addCash(_ kind: CashEvent.Kind, amount: Double, note: String, shop: String, ref: String? = nil, card: Bool? = nil,
                 approvedBy: String? = nil) {
        guard !training else { return }
        var approvedBy = approvedBy
        if let needed = kind.permission {
            guard let allowed = authorize(needed) else { return }
            approvedBy = allowed.by
        }
        ensureCode()
        cash.append(CashEvent(shop: shop, at: Self.now(), kind: kind, amount: Money.round2(amount), note: note, cashier: cashier?.name,
                              till: code, ref: ref, card: card, approvedBy: approvedBy))
        save(cash.filter { $0.till == code }, name: own("Cash"))
        switch kind {
        case .noSale: Records.shared.log(.drawerOpened, note.isEmpty ? (cashier?.name ?? "") : note)
        case .tabPaid: Records.shared.log(.cashMoved, note, amount: amount)
        default: Records.shared.log(.cashMoved, note.isEmpty ? kind.rawValue : note, amount: kind == .paidOut ? -amount : amount)
        }
        if let approvedBy { Records.shared.log(.tillApproved, kind.rawValue + " · " + approvedBy, amount: amount) }
    }

    private func myDay(_ day: DayReport) -> Bool { day.till == code || (day.till == nil && code == "A") || (day.till == nil && !severalTills) }

    /// When this till's last Z report of the shop ended ("" = never).
    func lastClose(_ shop: String) -> String { days.filter { $0.shop == shop && myDay($0) }.map(\.to).max() ?? "" }

    var nextZ: Int { (days.filter(myDay).map(\.number).max() ?? 0) + 1 }

    /// The X report: so far since the last close.
    func current(shop: String) -> DayReport {
        var report = CashDay.report(shop: shop, since: lastClose(shop), to: Self.now(), sales: sales, events: cash, number: nextZ,
                                    till: severalTills ? code : nil)
        report.till = code
        return report
    }

    /// The Z report: closes the day. Starts a new day from now.
    @discardableResult
    /// nil: the person signed in may not close the day and no manager has said yes.
    func closeDay(shop: String, counted: Double?, approvedBy: String? = nil) -> DayReport? {
        guard !training else { return current(shop: shop) }
        guard let allowed = authorize(.closeDay) else { return nil }
        let approvedBy = allowed.by
        ensureCode()
        var report = current(shop: shop)
        report.counted = counted.map { Money.round2($0) }
        report.closedBy = [cashier?.name, approvedBy].compactMap { $0 }.joined(separator: " · ")
        days.append(report)
        save(days.filter { $0.till == code }, name: own("Days"))
        Records.shared.log(.tillClosed, "Z\(report.number)" + (report.difference.map { " · " + Money.format($0) } ?? ""), amount: report.takings)
        return report
    }

    // MARK: cashiers and what they may do

    func saveSettings() {
        settingsUpdated = Self.now()
        save(TillSettingsFile(cashiers: cashiers, receipt: receipt, options: options, updated: settingsUpdated), name: "Settings.json")
    }

    /// Adds a person. false if the PIN isn't 4–8 digits, is already someone's, or couldn't be stored safely.
    @discardableResult
    func addCashier(name: String, pin: String, role: TillRole) -> Bool {
        guard PinCredentials.isValid(pin), !pinInUse(pin), let credential = TillPins.make(pin) else { return false }
        cashiers.append(Cashier(id: UUID().uuidString, name: name, pinHash: "", role: role, pin: credential))
        saveSettings()
        return true
    }

    /// Gives someone a new PIN (the owner or a manager resets a forgotten one). The old one stops working at once.
    @discardableResult
    func resetPin(for id: String, to pin: String) -> Bool {
        guard let index = cashiers.firstIndex(where: { $0.id == id }), PinCredentials.isValid(pin),
              !pinInUse(pin, except: id), let credential = TillPins.make(pin) else { return false }
        cashiers[index].pin = credential
        cashiers[index].pinHash = ""
        if cashier?.id == id { cashier = cashiers[index] }
        saveSettings()
        return true
    }

    /// Whether this PIN already belongs to someone (each person's PIN must be their own).
    func pinInUse(_ pin: String, except id: String? = nil) -> Bool {
        cashiers.contains { $0.id != id && TillPins.check(pin, $0) != .no }
    }

    /// The person whose PIN this is. A PIN saved by an older version is upgraded to the salted kind on the spot.
    private func person(withPin pin: String, where allowed: (Cashier) -> Bool = { _ in true }) -> Cashier? {
        for index in cashiers.indices where allowed(cashiers[index]) {
            guard case let .yes(upgrade) = TillPins.check(pin, cashiers[index]) else { continue }
            if let upgrade {
                cashiers[index].pin = upgrade
                cashiers[index].pinHash = ""
                saveSettings()
            }
            return cashiers[index]
        }
        return nil
    }

    func setRole(_ role: TillRole, for id: String) {
        guard let index = cashiers.firstIndex(where: { $0.id == id }) else { return }
        cashiers[index].role = role
        if cashier?.id == id { cashier = cashiers[index] }
        saveSettings()
    }

    func removeCashier(_ id: String) {
        cashiers.removeAll { $0.id == id }
        if cashier?.id == id { cashier = nil }
        saveSettings()
    }

    var hasManagers: Bool { cashiers.contains { ($0.role ?? .cashier).isManager } }

    /// The person serving may do this without a manager.
    // MARK: recipes

    /// Adds a recipe, or a new version of one (from now on; sales already made keep theirs). Needs Settings access.
    @discardableResult
    func saveRecipe(_ recipe: Recipe) -> Bool {
        guard may(.settings), !training else { return false }
        ensureCode()
        ownRecipes.append(recipe)
        recipes = TillSync.mergeIDs([recipes, [recipe]])
        save(ownRecipes, name: own("Recipes"))
        return true
    }

    /// The latest version of each item's recipe.
    var currentRecipes: [Recipe] {
        Dictionary(grouping: recipes, by: \.itemID).compactMap { $0.value.max { ($0.from, $0.version) < ($1.from, $1.version) } }
    }

    // MARK: who may do what – checked here, so no screen can skip it

    private var approvals = TillApprovals()
    /// Wrong manager PINs in a row; the PIN pad waits after too many. Kept across restarts, so closing and reopening
    /// the app doesn't give a guesser five fresh tries.
    @Published private(set) var pinLockout = TillStore.savedLockout() {
        didSet { Self.saveLockout(pinLockout) }
    }
    private static let lockoutKey = "till.pinLockout"
    private static func savedLockout() -> PinLockout {
        guard let data = UserDefaults.standard.data(forKey: lockoutKey),
              let saved = try? JSONDecoder().decode(PinLockout.self, from: data) else { return PinLockout() }
        return saved
    }
    private static func saveLockout(_ lockout: PinLockout) {
        if let data = try? JSONEncoder().encode(lockout) { UserDefaults.standard.set(data, forKey: lockoutKey) }
    }

    /// A manager's PIN for these actions. Gives a single-use yes for each (for two minutes), or nil: wrong PIN, or the
    /// pad is waiting after too many wrong ones.
    func approve(_ permissions: [TillPermission], pin: String) -> Cashier? {
        let now = Date()
        guard pinLockout.wait(at: now) == 0 else { return nil }
        guard let manager = manager(pin: pin) else {
            pinLockout.wrong(at: now)
            return nil
        }
        pinLockout.right()
        approvals.give(permissions, by: manager.name, at: now)
        return manager
    }

    /// The owner unlocked with this iPhone's Face ID or passcode (checked by iOS before this is called).
    func approveAsDeviceOwner(_ permissions: [TillPermission]) {
        approvals.give(permissions, by: String(localized: "Owner"), at: Date())
    }

    /// Whether this action may go ahead now: `by` is the manager who said yes (nil: the person signed in may do it).
    /// nil means no. A yes is used up.
    func authorize(_ permission: TillPermission) -> Allowed? {
        if may(permission) { return Allowed(by: nil) }
        guard let by = approvals.use(permission, at: Date()) else { return nil }
        return Allowed(by: by)
    }

    struct Allowed {
        /// The manager who said yes; nil when the person signed in may do it themselves.
        let by: String?
    }

    func may(_ permission: TillPermission) -> Bool {
        TillRoles.allows(cashier.map { $0.role ?? .cashier }, permission, cashierCan: options.cashierPermissions, hasManagers: hasManagers)
    }

    /// Signs in the cashier whose PIN this is.
    func signIn(pin: String) -> Bool {
        guard let found = person(withPin: pin) else { return false }
        cashier = found
        return true
    }

    /// A manager's (or the owner's) PIN, to allow one thing.
    func manager(pin: String) -> Cashier? {
        person(withPin: pin) { ($0.role ?? .cashier).isManager }
    }

    // MARK: clocking in and out

    func isClockedIn(_ person: String) -> Bool {
        clock.filter { $0.person == person }.max { $0.at < $1.at }?.start == true
    }

    func punch(_ person: String, shop: String, start: Bool) {
        ensureCode()
        let event = ClockEvent(person: person, shop: shop, at: Self.now(), start: start, till: code)
        ownClock.append(event)
        clock.append(event)
        save(ownClock, name: own("Clock"))
        Records.shared.log(start ? .clockedIn : .clockedOut, person)
    }

    // MARK: parked sales

    func park(_ lines: [SaleLine], shop: String, name: String, customer: String? = nil) {
        parked.append(ParkedSale(id: UUID().uuidString, name: name, at: Self.now(), shop: shop, lines: lines, customer: customer))
        storeParked()
    }

    func unpark(_ id: String) -> ParkedSale? {
        guard let index = parked.firstIndex(where: { $0.id == id }) else { return nil }
        let sale = parked.remove(at: index)
        storeParked()
        return sale
    }

    private func storeParked() {
        if let data = try? JSONEncoder().encode(parked) { UserDefaults.standard.set(data, forKey: "till.parked") }
    }

    // MARK: tables and open tabs (café / restaurant)

    /// The tables, and every order on them (open, paid in the last 30 days, joined), shared between the phones through
    /// iCloud like sales: each phone writes "Tables ~X" and "Tabs ~X"; every phone merges them all the same way
    /// (`Hospitality.mergeTables` / `mergeTabs`). This phone's own copy is also kept on the device.
    @Published private(set) var allTables: [DiningTable] = TillStore.load("till.tables") ?? []
    @Published private(set) var allTabs: [OpenTab] = TillStore.load("till.tabs") ?? []

    var tables: [DiningTable] { allTables.filter { $0.removed != true } }
    /// The orders still to pay for.
    var tabs: [OpenTab] { allTabs.filter(\.isOpen) }
    /// Items ordered on another phone after their table had paid: to take payment for or clear.
    var lateTabs: [OpenTab] { tabs.filter(\.isLate) }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Keeps this phone's tables and orders, here and (for the other phones) in iCloud.
    private func persistTables() {
        Self.store(allTables, "till.tables")
        if !code.isEmpty { save(allTables, name: own("Tables")) }
    }
    private func persistTabs() {
        allTabs = Hospitality.mergeTabs([allTabs])
        Self.store(allTabs, "till.tabs")
        if !code.isEmpty { save(allTabs, name: own("Tabs")) }
    }

    /// The other phones' tables and orders, merged with this phone's (from `loadExtras`).
    private func mergeTablesFromTills() {
        let tables = Hospitality.mergeTables([allTables] + group("Tables", as: [DiningTable].self).map(\.value))
        if tables != allTables {
            allTables = tables
            persistTables()
        }
        let tabs = Hospitality.mergeTabs([allTabs] + group("Tabs", as: [OpenTab].self).map(\.value))
        if tabs != allTabs {
            allTabs = tabs
            persistTabs()
        }
    }

    func saveTable(_ table: DiningTable) {
        ensureCode()
        var table = table
        table.updated = Self.now()
        if let i = allTables.firstIndex(where: { $0.id == table.id }) { allTables[i] = table } else { allTables.append(table) }
        persistTables()
    }

    /// Only a table with nothing open on it can be removed.
    func removeTable(_ id: String) {
        guard !tabs.contains(where: { $0.table == id }), let i = allTables.firstIndex(where: { $0.id == id }) else { return }
        allTables[i].removed = true
        allTables[i].updated = Self.now()
        persistTables()
    }

    /// The order open on a table (not counting items ordered after its last bill was paid).
    func tab(on table: String) -> OpenTab? { tabs.first { $0.table == table && !$0.isLate } }

    /// The stored order with that id (following "joined into" when two phones opened the table at once).
    func tab(id: String) -> OpenTab? {
        let id = Hospitality.follow(id, in: allTabs)
        return allTabs.first { $0.id == id }
    }

    func openTab(table: String, shop: String, covers: Int) -> OpenTab {
        if let open = tab(on: table) { return open }
        ensureCode()
        let now = Self.now()
        let new = OpenTab(shop: shop, table: table, covers: max(1, covers), openedAt: now, openedBy: cashier?.name, updated: now)
        allTabs.append(new)
        persistTabs()
        return new
    }

    /// Saves this till's version of an order. Items it didn't have (another phone added them since) stay; `removing`
    /// (taken off here) stay off. An order paid on another phone meanwhile stays paid: what this till added goes on an
    /// order of its own for the table ("ordered after the bill was paid"). Returns the order as stored.
    @discardableResult
    func saveTab(_ edited: OpenTab, removing: Set<String> = []) -> OpenTab {
        ensureCode()
        let now = Self.now()
        let id = Hospitality.follow(edited.id, in: allTabs)
        guard let i = allTabs.firstIndex(where: { $0.id == id }) else {
            var new = edited
            new.updated = now
            allTabs.append(new)
            persistTabs()
            return new
        }
        let stored = allTabs[i]
        if stored.closedAt != nil {
            let billed = Set(stored.lines.map(\.id))
            let extra = edited.lines.filter { !billed.contains($0.id) && !removing.contains($0.id) }
            guard !extra.isEmpty else { return stored }
            let late = Hospitality.late(after: stored, lines: extra, at: now)
            if let j = allTabs.firstIndex(where: { $0.id == late.id }) {
                allTabs[j] = Hospitality.apply(late, removing: removing, to: allTabs[j], at: now)
            } else {
                allTabs.append(late)
            }
            persistTabs()
            return tab(id: late.id) ?? late
        }
        allTabs[i] = Hospitality.apply(edited, removing: removing, to: stored, at: now)
        // items ordered after the bill, all taken off: nothing left to pay
        if allTabs[i].isLate && allTabs[i].lines.isEmpty { allTabs[i].closedAt = now }
        persistTabs()
        return tab(id: id) ?? allTabs[i]
    }

    /// The table has paid for `billed` (or was cleared with nothing on it). Items another phone added that weren't on
    /// the bill become their own order on the table, so they're never lost.
    func closeTab(_ id: String, billed: [SaleLine], removing: Set<String> = []) {
        let id = Hospitality.follow(id, in: allTabs)
        guard let stored = allTabs.first(where: { $0.id == id }), stored.closedAt == nil else { return }
        ensureCode()
        let now = Self.now()
        var paid = stored
        paid.lines = billed
        paid.removedLines = Array(Set(stored.removedLines ?? []).union(removing)).sorted()
        paid.closedAt = now
        paid.updated = now
        allTabs = Hospitality.mergeTabs([allTabs, [paid]])
        persistTabs()
    }

    // MARK: customers and gift cards

    func saveCustomer(_ customer: Customer) {
        ensureCode()
        var changed = customer
        changed.at = Self.now()
        ownCustomers.removeAll { $0.id == changed.id }
        ownCustomers.append(changed)
        customers.removeAll { $0.id == changed.id }
        customers.append(changed)
        customers.sort { $0.name.lowercased() < $1.name.lowercased() }
        save(ownCustomers, name: own("Customers"))
    }

    func customer(_ id: String?) -> Customer? { id.flatMap { id in customers.first { $0.id == id } } }

    func balance(_ customer: Customer) -> CustomerBalance {
        CustomerMaths.balance(customer.id, sales: sales, events: cash, loyalty: options.loyalty)
    }

    var giftCards: [GiftCard] { GiftCards.sold(in: sales) }

    func giftCard(_ code: String) -> GiftCard? {
        let clean = code.filter(\.isNumber)
        return giftCards.first { $0.code == clean }
    }

    func newGiftCode() -> String { GiftCards.newCode(taken: Set(giftCards.map(\.code))) }

    // MARK: layaways

    private func storeLayaway(_ layaway: Layaway) {
        var changed = layaway
        changed.updated = Self.now()
        ownLayaways.removeAll { $0.id == changed.id }
        ownLayaways.append(changed)
        layaways.removeAll { $0.id == changed.id }
        layaways.insert(changed, at: 0)
        save(ownLayaways, name: own("Layaways"))
    }

    /// Keeps the basket for a customer, with a first deposit (cash into this drawer, or card).
    @discardableResult
    func startLayaway(lines: [SaleLine], shop: String, customer: String, deposit: Double, card: Bool) -> Layaway? {
        guard !training, !lines.isEmpty else { return nil }
        ensureCode()
        let layaway = Layaway(shop: shop, customer: customer, lines: lines, at: Self.now(), updated: Self.now(), till: code)
        storeLayaway(layaway)
        if deposit > 0 { pay(layaway, amount: deposit, card: card) }
        return layaway
    }

    func pay(_ layaway: Layaway, amount: Double, card: Bool) {
        let name = customer(layaway.customer)?.name ?? ""
        addCash(.deposit, amount: amount, note: name, shop: layaway.shop, ref: layaway.id, card: card ? true : nil)
    }

    func paid(_ layaway: Layaway) -> Double { Layaways.paid(layaway.id, events: cash) }

    /// They take the goods: the sale happens now (stock, takings), paid by the deposits plus the rest.
    func collect(_ layaway: Layaway, rest: PaymentKind, context: ModelContext) -> Sale? {
        guard layaway.status == .open, !training else { return nil }
        let deposits = paid(layaway)
        let left = Money.round2(max(0, layaway.total - deposits))
        var parts = [SalePayment(kind: .layaway, amount: min(deposits, layaway.total), ref: layaway.id)]
        if left > 0 { parts.append(SalePayment(kind: rest, amount: left)) }
        let sale = record(lines: layaway.lines, shop: layaway.shop, payment: left > 0 ? rest : .layaway, tendered: nil,
                          split: parts, customer: layaway.customer, context: context)
        var done = layaway
        done.status = .collected
        done.sale = sale.id
        storeLayaway(done)
        return sale
    }

    /// Cancelled: the deposits go back (cash from this drawer, or card).
    func cancel(_ layaway: Layaway, card: Bool, approvedBy: String?) {
        guard layaway.status == .open, !training else { return }
        guard let allowed = authorize(.refund) else { return }
        let approvedBy = allowed.by
        let back = paid(layaway)
        if back > 0 {
            addCash(.deposit, amount: -back, note: customer(layaway.customer)?.name ?? "", shop: layaway.shop, ref: layaway.id,
                    card: card ? true : nil, approvedBy: approvedBy)
        }
        var done = layaway
        done.status = .cancelled
        storeLayaway(done)
    }

    // MARK: moving stock between shops

    /// Takes units off one shop's stock and adds them to another's (both counts are updated and it's logged).
    func move(_ units: Double, of item: PriceItem, from: String, to: String, invoices: [HistoryEntry]) {
        guard units > 0, from != to, !training else { return }
        // it leaves now; it reaches the other shop when they say it arrived (`receive`)
        let here = StockMaths.levels(items: [item], shop: from, invoices: invoices, sales: sales, counts: counts).first
        setCount(max(0, (here?.onHand ?? 0) - units), itemID: item.id, name: item.name + " → " + Shops.reportName(to), shop: from)
        ensureCode()
        let transfer = StockTransfer(itemID: item.id, name: item.name, units: units, from: from, to: to, sentAt: Self.now(),
                                     sentBy: cashier?.name)
        keep(transfer)
    }

    /// A transfer arrived: what actually came goes into the shop's stock, once.
    func receive(_ transfer: StockTransfer, units: Double, item: PriceItem, invoices: [HistoryEntry]) {
        guard transfer.inTransit, units >= 0, !training else { return }
        let there = StockMaths.levels(items: [item], shop: transfer.to, invoices: invoices, sales: sales, counts: counts).first
        setCount((there?.onHand ?? 0) + units, itemID: item.id, name: item.name + " ← " + Shops.reportName(transfer.from),
                 shop: transfer.to)
        keep(Transfers.receive(transfer, units: units, by: cashier?.name, at: Self.now()))
    }

    private func keep(_ transfer: StockTransfer) {
        ensureCode()
        ownTransfers.removeAll { $0.id == transfer.id }
        ownTransfers.append(transfer)
        transfers = Transfers.merge([transfers, [transfer]])
        save(ownTransfers, name: own("Transfers"))
    }

    /// A finished stocktake: every counted item's count saved together.
    func commit(_ take: Stocktake, names: [String: String]) {
        guard !training else { return }
        for (itemID, count) in take.counted.sorted(by: { $0.key < $1.key }) {
            setCount(count, itemID: itemID, name: (names[itemID] ?? itemID) + " · " + String(localized: "stocktake"), shop: take.shop)
        }
    }

    // MARK: batches and expiry dates

    func addBatch(itemID: String, name: String, shop: String, code batchCode: String, expiry: String, qty: Double) {
        ensureCode()
        let batch = StockBatch(itemID: itemID, shop: shop, code: batchCode, expiry: expiry, qty: qty, at: Self.now(), till: code)
        ownBatches.append(batch)
        batches.append(batch)
        save(ownBatches, name: own("Batches"))
        Records.shared.log(.stockCounted, name + " · " + String(localized: "batch \(batchCode), use by \(expiry)"))
    }

    /// Takes a batch away (entered by mistake): only one this till added.
    func removeBatch(_ id: String) -> Bool {
        guard ownBatches.contains(where: { $0.id == id }) else { return false }
        ownBatches.removeAll { $0.id == id }
        batches.removeAll { $0.id == id }
        save(ownBatches, name: own("Batches"))
        return true
    }

    static var today: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// What's left of each batch of an item on the shelf, shortest-dated first.
    func shelf(of item: PriceItem, shop: String, onHand: Double) -> [BatchOnShelf] {
        BatchMaths.onShelf(batches.filter { $0.itemID == item.id && $0.shop == shop }, onHand: onHand, today: Self.today)
    }

    // MARK: stock

    /// Stock that came in without a checked invoice (bought at a cash and carry, moved from another shop):
    /// the count becomes what's there now plus this.
    func addStock(_ units: Double, level: StockLevel, shop: String) {
        setCount(level.onHand + units, itemID: level.itemID, name: level.name + " (+\(units.formatted()))", shop: shop)
    }

    func setCount(_ count: Double, itemID: String, name: String, shop: String) {
        ensureCode()
        Records.shared.log(.stockCounted, name + " · \(count.formatted())")
        let entry = StockCount(itemID: itemID, shop: shop, count: count, at: Self.now())
        ownCounts.removeAll { $0.itemID == itemID && $0.shop == shop }
        ownCounts.append(entry)
        counts.removeAll { $0.itemID == itemID && $0.shop == shop }
        counts.append(entry)
        storeCounts()
        alerted.remove(shop + "|" + itemID)
    }

    private func storeCounts() {
        save(ownCounts, name: own("Counts"))
        // kept as before too, for the backup
        if let data = try? JSONEncoder().encode(counts) { UserDefaults.standard.set(data, forKey: Self.countsKey) }
    }

    func levels(items: [PriceItem], shop: String, invoices: [HistoryEntry]) -> [StockLevel] {
        StockMaths.levels(items: items, shop: shop, invoices: invoices, sales: sales, counts: counts)
    }

    /// Items already warned about (until they're restocked or counted again), so one low item doesn't nag every sale.
    private var alerted: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.alertedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.alertedKey) }
    }

    /// After a sale: anything that just went low gets an order drafted for its supplier (in Suppliers › Orders,
    /// ready to check and send – never sent by itself) and one notification.
    func checkLowStock(shop: String, items ids: [String], context: ModelContext) {
        guard !ids.isEmpty else { return }
        let items = AppData.items(context)
        let levels = levels(items: items.filter { ids.contains($0.id) }, shop: shop, invoices: AppData.entries(context))
        var warned = alerted
        // restocked items can warn again later
        for level in levels where !level.isLow { warned.remove(shop + "|" + level.itemID) }
        let fresh = levels.filter { $0.isLow && !warned.contains(shop + "|" + $0.itemID) }
        guard !fresh.isEmpty else {
            alerted = warned
            return
        }
        for level in fresh { warned.insert(shop + "|" + level.itemID) }
        alerted = warned
        let drafts = StockMaths.reorders(fresh, items: items, noSupplier: String(localized: "No supplier set"))
        for draft in drafts { OrderStore.shared.addToDraft(supplier: draft.supplier, shop: shop, lines: draft.lines) }
        let content = UNMutableNotificationContent()
        content.title = fresh.count == 1 ? String(localized: "\(fresh[0].name) is running low")
                                         : String(localized: "\(fresh.count) items are running low")
        content.body = drafts.count == 1 ? String(localized: "An order for \(drafts[0].supplier) is ready to check and send in Suppliers › Orders.")
                                         : String(localized: "Orders for \(drafts.count) suppliers are ready to check and send in Suppliers › Orders.")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "chargecheck.low." + UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: backup

    func restore(counts list: [StockCount]?) {
        guard let list else { return }
        counts = TillSync.mergeCounts([counts, list])
        if let data = try? JSONEncoder().encode(counts) { UserDefaults.standard.set(data, forKey: Self.countsKey) }
    }

    /// A new phone: every till's files from iCloud (after restoring the backup).
    func pullFromCloud() async {
        let files = await Task.detached(priority: .utility) { CloudFolder.readAll(folder: TillStore.folder) }.value
        let extras = await Task.detached(priority: .utility) { CloudFolder.readAll(folder: TillStore.tillFolder) }.value
        for file in files { AppFiles.write(file.data, folder: Self.folder, name: file.name) }
        for file in extras where file.name != "Products.json" { AppFiles.write(file.data, folder: Self.tillFolder, name: file.name) }
        load()
        loadExtras()
        ensureCode()
    }
}

/// "Till ~A.json": which device is till A.
struct TillIdentity: Codable {
    var device: String
    var at: String
}

struct Cashier: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    /// Before 21 Nov 2026: an unsalted fingerprint of the PIN. Emptied once `pin` is set (on the next sign-in).
    var pinHash: String
    /// nil: a cashier (people added before roles).
    var role: TillRole?
    /// The PIN as a slow, salted fingerprint (never the PIN itself). nil: only the old fingerprint exists.
    var pin: PinCredential?
}

struct ParkedSale: Codable, Identifiable {
    var id: String
    var name: String
    var at: String
    var shop: String
    var lines: [SaleLine]
    var customer: String?
}

/// What's printed on every receipt.
struct ReceiptSettings: Codable, Equatable {
    var header = ""
    var footer = ""
    var vatNumber = ""
    /// Ask "Receipt?" after a sale (off: straight to the next sale, the receipt is still in Sales).
    var askForReceipt = true
}

/// Shared by every till: what cashiers may do, meal deals, points, scale labels, expiry warnings.
struct TillOptions: Codable, Equatable {
    var cashierCan: [String] = TillPermission.cashierDefault.map(\.rawValue).sorted()
    var deals: [MealDeal] = []
    var loyalty = LoyaltySettings()
    var loyaltyOn = false
    var scaleCarries: ScaleLabelValue = .price
    /// Warn about batches this many days before they expire.
    var expiryDays = 30
    var vouchers: [Voucher] = []

    var cashierPermissions: Set<TillPermission> { Set(cashierCan.compactMap(TillPermission.init(rawValue:))) }

    init() {}

    enum CodingKeys: String, CodingKey { case cashierCan, deals, loyalty, loyaltyOn, scaleCarries, expiryDays, vouchers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cashierCan = (try? c.decode([String].self, forKey: .cashierCan)) ?? TillPermission.cashierDefault.map(\.rawValue).sorted()
        deals = (try? c.decode([MealDeal].self, forKey: .deals)) ?? []
        loyalty = (try? c.decode(LoyaltySettings.self, forKey: .loyalty)) ?? LoyaltySettings()
        loyaltyOn = (try? c.decode(Bool.self, forKey: .loyaltyOn)) ?? false
        scaleCarries = (try? c.decode(ScaleLabelValue.self, forKey: .scaleCarries)) ?? .price
        expiryDays = (try? c.decode(Int.self, forKey: .expiryDays)) ?? 30
        vouchers = (try? c.decode([Voucher].self, forKey: .vouchers)) ?? []
    }
}

struct TillSettingsFile: Codable {
    var cashiers: [Cashier]
    var receipt: ReceiptSettings
    var options: TillOptions?
    var updated: String?
}

/// An exchange started at the till: items from `sale` brought back, worth `credit`, put towards the new items.
struct ExchangeStart: Identifiable, Equatable {
    let id = UUID()
    let sale: Sale
    /// Line id → how many came back.
    let quantities: [String: Double]
    let credit: Double
    /// Any difference owed to the customer goes on their account instead of back the way they paid.
    var toCredit = false
}
