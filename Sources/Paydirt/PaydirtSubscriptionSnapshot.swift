import Foundation
import StoreKit

/// What the App Store says about this person's subscription right now.
///
/// Paydirt attaches it to every form's answers, so a feature request shows the
/// same plan, price and trial details a cancellation does. It is read on the
/// device from StoreKit 2, which also sees purchases made through RevenueCat,
/// Superwall or any other library. Reading it shows no prompt.
struct PaydirtSubscriptionState: Equatable {
    var productId: String
    var subscriptionGroupId: String?
    var isTrial: Bool
    var usedIntroOffer: Bool
    var willAutoRenew: Bool?
    var localizedPrice: String?
    var catalogPrice: Double?
    var currencyCode: String?
    var billingPeriod: String?
    /// Start of the current period. For a free trial, the day the trial began.
    var periodStartedAt: Date
    var originalPurchaseDate: Date?
    var expirationDate: Date?
    var transactionId: String?
    var originalTransactionId: String?
}

enum PaydirtSubscriptionReading: Equatable {
    /// Not read yet, or the App Store could not be asked. Nothing is attached.
    case unknown
    /// The App Store reports no active subscription for this Apple ID.
    case none
    case active(PaydirtSubscriptionState)
}

enum PaydirtSubscriptionSnapshot {
    /// Keys a snapshot may add to subscription details the app already sent,
    /// for example a cancellation reported without its price.
    static let fillableKeys: Set<String> = [
        "plan_status", "localized_price", "catalog_price", "currency_code",
        "billing_period", "expiration_date", "trial_day", "trial_length_days",
        "period_started_at", "original_purchase_date", "app_user_id",
    ]

    /// The `subscription` object for a reading, or nil when nothing is known.
    static func subscription(
        for reading: PaydirtSubscriptionReading,
        userId: String?,
        now: Date = Date()
    ) -> [String: Any]? {
        var values: [String: Any] = ["provider": "storekit", "snapshot": "sdk_observation"]
        if let userId, !userId.isEmpty { values["app_user_id"] = userId }

        switch reading {
        case .unknown:
            return nil
        case .none:
            values["plan_status"] = "none"
            return values
        case .active(let state):
            let iso = ISO8601DateFormatter()
            values["plan_status"] = state.isTrial ? "trial" : "paid"
            values["product_id"] = state.productId
            values["period_type"] = state.isTrial ? "Trial" : (state.usedIntroOffer ? "Intro" : "Normal")
            values["store"] = "app_store"
            values["period_started_at"] = iso.string(from: state.periodStartedAt)
            if let value = state.subscriptionGroupId { values["subscription_group_id"] = value }
            if let value = state.willAutoRenew { values["will_renew"] = value }
            if let value = state.localizedPrice { values["localized_price"] = value }
            if let value = state.catalogPrice { values["catalog_price"] = value }
            if let value = state.currencyCode { values["currency_code"] = value }
            if let value = state.billingPeriod { values["billing_period"] = value }
            if let value = state.originalPurchaseDate { values["original_purchase_date"] = iso.string(from: value) }
            if let value = state.expirationDate { values["expiration_date"] = iso.string(from: value) }
            if let value = state.transactionId { values["transaction_id"] = value }
            if let value = state.originalTransactionId { values["original_transaction_id"] = value }
            if state.isTrial {
                values["trial_day"] = trialDay(startedAt: state.periodStartedAt, now: now)
                if let end = state.expirationDate {
                    values["trial_length_days"] = trialLengthDays(startedAt: state.periodStartedAt, endsAt: end)
                }
            }
            return values
        }
    }

    /// Day 1 is the day the trial began.
    static func trialDay(startedAt: Date, now: Date) -> Int {
        max(1, Int(floor(now.timeIntervalSince(startedAt) / 86_400)) + 1)
    }

    static func trialLengthDays(startedAt: Date, endsAt: Date) -> Int {
        max(1, Int((endsAt.timeIntervalSince(startedAt) / 86_400).rounded()))
    }

    /// Adds the snapshot to a form's metadata without replacing anything the
    /// app sent itself.
    static func merge(
        into metadata: [String: Any]?,
        reading: PaydirtSubscriptionReading,
        userId: String?,
        now: Date = Date()
    ) -> [String: Any]? {
        guard let snapshot = subscription(for: reading, userId: userId, now: now) else { return metadata }
        var merged = metadata ?? [:]

        // SDK 1.x apps send their own `revenuecat` object. Leave those as they are.
        if merged["revenuecat"] != nil && merged["subscription"] == nil { return metadata }

        guard var existing = merged["subscription"] as? [String: Any] else {
            if merged["subscription"] != nil { return metadata }
            merged["subscription"] = snapshot
            return merged
        }

        // The app already described the subscription, as a cancellation does.
        // Fill only what it left out, and only for the same product.
        let sameProduct: Bool = {
            guard let theirs = existing["product_id"] as? String else { return true }
            guard let ours = snapshot["product_id"] as? String else { return false }
            return theirs == ours
        }()
        guard sameProduct else { return metadata }
        for key in fillableKeys where existing[key] == nil {
            if let value = snapshot[key] { existing[key] = value }
        }
        merged["subscription"] = existing
        return merged
    }
}

/// Holds the latest reading so a form can attach it without waiting.
final class PaydirtSubscriptionContext {
    static let shared = PaydirtSubscriptionContext()

    private let lock = NSLock()
    private var reading: PaydirtSubscriptionReading = .unknown
    private var enabled = true
    private var refreshTask: Task<Void, Never>?

    func setEnabled(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        enabled = value
        if !value { reading = .unknown }
    }

    func current() -> PaydirtSubscriptionReading {
        lock.lock(); defer { lock.unlock() }
        return enabled ? reading : .unknown
    }

    /// Used by tests and by `refresh()`.
    func store(_ value: PaydirtSubscriptionReading) {
        lock.lock(); defer { lock.unlock() }
        if enabled { reading = value }
    }

    /// Asks the App Store again. Safe to call often: one read runs at a time.
    func refresh() {
        lock.lock()
        let shouldStart = enabled && refreshTask == nil
        lock.unlock()
        guard shouldStart else { return }

        let task = Task { [weak self] in
            let value = await PaydirtSubscriptionContext.readFromStoreKit()
            guard let self else { return }
            self.lock.lock()
            // A failed read never erases what an earlier read learned.
            if self.enabled, value != .unknown || self.reading == .unknown { self.reading = value }
            self.refreshTask = nil
            self.lock.unlock()
        }
        lock.lock(); refreshTask = task; lock.unlock()
    }

    func metadata(merging base: [String: Any]?, userId: String?) -> [String: Any]? {
        let reading = current()
        guard reading != .unknown else { return base }
        return PaydirtSubscriptionSnapshot.merge(
            into: base,
            reading: reading,
            userId: userId ?? PaydirtRevenueCatBridge.appUserId()
        )
    }

    /// 39.99 as a decimal becomes 39.989999999999995 through NSDecimalNumber.
    /// Going through its text keeps the catalog price exact.
    static func catalogPrice(_ price: Decimal) -> Double? {
        Double("\(price)")
    }

    static func readFromStoreKit() async -> PaydirtSubscriptionReading {
        var latest: Transaction?
        for await result in Transaction.currentEntitlements {
            guard
                case .verified(let transaction) = result,
                transaction.productType == .autoRenewable,
                transaction.revocationDate == nil
            else { continue }
            if let expiration = transaction.expirationDate, expiration <= Date() { continue }
            if latest == nil || transaction.purchaseDate > latest!.purchaseDate { latest = transaction }
        }
        guard let transaction = latest else { return .none }

        let product = try? await Product.products(for: [transaction.productID]).first
        let subscription = product?.subscription

        var willAutoRenew: Bool?
        if let statuses = try? await subscription?.status {
            for status in statuses {
                guard
                    case .verified(let statusTransaction) = status.transaction,
                    statusTransaction.originalID == transaction.originalID,
                    case .verified(let renewalInfo) = status.renewalInfo
                else { continue }
                willAutoRenew = renewalInfo.willAutoRenew
            }
        }

        let usedIntroOffer = transaction.offerType == .introductory
        let isTrial = usedIntroOffer && subscription?.introductoryOffer?.paymentMode == .freeTrial

        return .active(PaydirtSubscriptionState(
            productId: transaction.productID,
            subscriptionGroupId: transaction.subscriptionGroupID,
            isTrial: isTrial,
            usedIntroOffer: usedIntroOffer,
            willAutoRenew: willAutoRenew,
            localizedPrice: product?.displayPrice,
            catalogPrice: product.flatMap { catalogPrice($0.price) },
            currencyCode: product?.priceFormatStyle.currencyCode,
            billingPeriod: subscription.map { billingPeriod($0.subscriptionPeriod) },
            periodStartedAt: transaction.purchaseDate,
            originalPurchaseDate: transaction.originalPurchaseDate,
            expirationDate: transaction.expirationDate,
            transactionId: String(transaction.id),
            originalTransactionId: String(transaction.originalID)
        ))
    }

    static func billingPeriod(_ period: Product.SubscriptionPeriod) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: unit = "period"
        }
        return "\(period.value) \(unit)"
    }
}

/// Reads RevenueCat's app user ID when the app has RevenueCat configured and
/// gave Paydirt no user ID of its own, so answers can be matched to the
/// customer in RevenueCat. Paydirt does not link RevenueCat: this asks the
/// Objective-C runtime, and returns nil whenever anything is missing.
enum PaydirtRevenueCatBridge {
    static func appUserId() -> String? {
        guard let purchasesClass = NSClassFromString("RCPurchases") else { return nil }
        let classObject = purchasesClass as AnyObject
        guard
            classObject.responds(to: NSSelectorFromString("isConfigured")),
            classObject.responds(to: NSSelectorFromString("sharedPurchases")),
            (classObject.value(forKey: "isConfigured") as? Bool) == true,
            let purchases = classObject.value(forKey: "sharedPurchases") as? NSObject,
            purchases.responds(to: NSSelectorFromString("appUserID")),
            let identifier = purchases.value(forKey: "appUserID") as? String,
            !identifier.isEmpty
        else { return nil }
        return identifier
    }
}
