import Foundation
import StoreKit
import ChargeCheckCore

enum BuyOutcome: Equatable {
    /// Bought. `scans` is how many scans were added (0 for a subscription).
    case done(scans: Int)
    case cancelled
    /// Waiting for approval (Ask to Buy, bank check). It is added automatically when approved.
    case pending
    case failed(String)
}

/// Subscriptions, scan packs and the scans a non-subscriber has left (StoreKit 2).
@MainActor
final class Store: ObservableObject {
    @Published private(set) var plans: [Product] = []
    @Published private(set) var packs: [Product] = []
    /// The subscription the user has now, if any.
    @Published private(set) var subscribedProductID: String?
    @Published private(set) var trialAvailable = true
    @Published private(set) var ledger: ScanLedger
    @Published private(set) var loadStatus = String(localized: "Not loaded yet")
    @Published private(set) var checkedEntitlements = false

    private let defaults: UserDefaults
    private var updates: Task<Void, Never>?

    private enum Keys {
        static let ledger = "scan.ledger"
        /// Old test switches ("unlock everything", "use the free version"). Removed on 4 Dec 2026 so the beta always
        /// shows what was really bought; any value left from an older beta is cleared on start.
        static let oldTestSwitches = ["test.asFree", "test.tier"]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.ledger), let saved = try? JSONDecoder().decode(ScanLedger.self, from: data) {
            ledger = saved
        } else {
            ledger = ScanLedger()
        }
        Keys.oldTestSwitches.forEach { defaults.removeObject(forKey: $0) }
        saveLedger()
    }

    /// Only what was really bought: no switch in the app can turn Pro on or off. (The cloud's screenshot run may
    /// start the simulator as free, packs or pro with a launch argument; that can't happen on a real iPhone.)
    var isSubscribed: Bool {
        if let tier = Self.screenshotTier { return tier == "pro" }
        return subscribedProductID != nil
    }

    private static let screenshotTier: String? = {
        #if targetEnvironment(simulator)
        let value = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["test.tier"] as? String
        return value?.isEmpty == false ? value : nil
        #else
        return nil
        #endif
    }()

    /// Free, scan packs (any pack bought, ever) or Pro (a subscription).
    var tier: Tier {
        if isSubscribed { return .pro }
        if Self.screenshotTier == "packs" { return .packs }
        if Self.screenshotTier == "free" { return .free }
        return ledger.hasBought ? .packs : .free
    }

    func allows(_ feature: Feature) -> Bool {
        Plans.allows(feature, tier: tier)
    }

    var credits: Int { ledger.credits }

    /// A subscriber can always scan; a free user needs a scan (from a pack or an ad).
    var canScan: Bool { isSubscribed || credits > 0 }

    var yearly: Product? { plans.first { $0.id == Products.yearly } }
    var monthly: Product? { plans.first { $0.id == Products.monthly } }

    // MARK: - starting up

    /// The app is only the host of the unit tests: it leaves StoreKit to their test session.
    static let hostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Call once when the app opens.
    func start() {
        // under the unit tests the app is only their host: its own store stays off, so the tests' StoreKit test
        // session is the only one talking to StoreKit (otherwise the app reaches the real sandbox first)
        if Self.hostingTests { return }
        if updates == nil {
            updates = Task { [weak self] in
                for await result in Transaction.updates {
                    await self?.handle(result)
                }
            }
        }
        Task {
            await refresh()
            await finishUnfinished()
            await loadProducts()
        }
    }

    func loadProducts() async {
        do {
            let found = try await Product.products(for: Products.plans + Products.packOrder)
            plans = Products.plans.compactMap { id in found.first { $0.id == id } }
            packs = Products.packOrder.compactMap { id in found.first { $0.id == id } }
            loadStatus = "\(plans.count) of 2 plans and \(packs.count) of 3 packs returned by the App Store"
            if let subscription = (yearly ?? monthly)?.subscription {
                trialAvailable = await subscription.isEligibleForIntroOffer
            }
        } catch {
            loadStatus = String(localized: "App Store error: \(error.localizedDescription)")
        }
    }

    /// Works out whether there is an active subscription.
    func refresh() async {
        var active: String?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result, transaction.revocationDate == nil else { continue }
            if let plan = Products.plan(transaction.productID), active != Products.yearly {
                active = plan
            }
        }
        // straight after a purchase the list above can lag behind (seen in the sandbox): ask for each plan's latest
        // transaction too, so a subscription that was just bought unlocks Pro at once
        if active == nil {
            for id in Products.plans + Array(Products.oldPlans.keys) {
                guard let result = await Transaction.latest(for: id), case .verified(let transaction) = result,
                      transaction.revocationDate == nil, (transaction.expirationDate ?? .distantPast) > Date() else { continue }
                active = Products.plan(transaction.productID)
                break
            }
        }
        subscribedProductID = active
        checkedEntitlements = true
    }

    /// Pack purchases that were paid for but not yet counted (for example the app closed mid-purchase).
    private func finishUnfinished() async {
        for await result in Transaction.unfinished {
            await handle(result)
        }
    }

    // MARK: - purchases

    /// Counts a purchase. Only purchases Apple has verified are accepted.
    func handle(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        if Products.packs[transaction.productID] != nil {
            if transaction.revocationDate == nil {
                ledger.creditPack(productID: transaction.productID, transactionID: String(transaction.id))
                saveLedger()
            }
            await transaction.finish()
        } else {
            // a subscription: unlock straight away from the verified purchase itself, then check the full list
            if let plan = Products.plan(transaction.productID), transaction.revocationDate == nil,
               (transaction.expirationDate ?? .distantFuture) > Date() {
                subscribedProductID = plan
            }
            await transaction.finish()
            await refresh()
        }
    }

    func buy(_ product: Product) async -> BuyOutcome {
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                guard case .verified = verification else { return .failed(String(localized: "The App Store couldn't verify this purchase.")) }
                let before = credits
                await handle(verification)
                return .done(scans: credits - before)
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed(String(localized: "The purchase didn't finish."))
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// "Restore purchases": asks the App Store again, then re-checks. Returns true when a subscription was found.
    func restore() async -> Bool {
        try? await AppStore.sync()
        await finishUnfinished()
        await refresh()
        return subscribedProductID != nil
    }

    // MARK: - scans for free users

    /// Takes up to `wanted` scans. Returns how many could be taken.
    func useScans(_ wanted: Int = 1) -> Int {
        let taken = ledger.use(wanted)
        if taken > 0 { saveLedger() }
        return taken
    }

    func refundScan() {
        ledger.refund()
        saveLedger()
    }

    /// One scan for one ad. Only called when the ad network confirms the reward.
    func addAdReward() {
        ledger.addAdReward()
        saveLedger()
    }

    @discardableResult
    func restoreScans(from scans: ScanCredits?) -> Int {
        let added = ledger.restore(from: scans)
        if added > 0 { saveLedger() }
        return added
    }

    /// TEST BUILDS ONLY – Ramyar's own testing. Remove before the App Store release (see MIGRATION.md).
    func addTestScans(_ count: Int = 5) {
        guard AppConfig.testBuild else { return }
        ledger.refund(count)
        saveLedger()
    }

    func adoptLegacyScans(_ count: Int) {
        ledger.adopt(legacyCredits: count)
        saveLedger()
    }

    private func saveLedger() {
        if let data = try? JSONEncoder().encode(ledger) { defaults.set(data, forKey: Keys.ledger) }
    }
}
