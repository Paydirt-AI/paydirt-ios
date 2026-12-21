import XCTest
@testable import Paydirt

private actor QuietClient: PaydirtConversationClient {
    func sendMessage(formId: String, message: String, conversationHistory: [ConversationMessage], previousResponseId: String?, appContext: String?) async throws -> FollowUpResponse {
        FollowUpResponse(follow_up_question: "Anything else?", is_complete: false, response_id: "follow-up")
    }
    func submitResponse(submissionId: UUID, formId: String, userId: String?, conversation: [ConversationMessage], metadata: [String: Any]?, status: String, snapshotVersion: Int) async throws {
        throw URLError(.notConnectedToInternet)
    }
    func transcribeAudio(audioData: Data) async throws -> String { "" }
}

final class SubscriptionSnapshotTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func trial(dayLength: Double = 7) -> PaydirtSubscriptionState {
        PaydirtSubscriptionState(
            productId: "pro.yearly", subscriptionGroupId: "group", isTrial: true, usedIntroOffer: true,
            willAutoRenew: true, localizedPrice: "$39.99", catalogPrice: 39.99, currencyCode: "USD",
            billingPeriod: "1 year", periodStartedAt: start, originalPurchaseDate: start,
            expirationDate: start.addingTimeInterval(dayLength * 86_400),
            transactionId: "1", originalTransactionId: "1"
        )
    }

    func testTrialCarriesPlanPriceAndTheDayOfTheTrial() throws {
        let now = start.addingTimeInterval(2.5 * 86_400)
        let values = try XCTUnwrap(PaydirtSubscriptionSnapshot.subscription(for: .active(trial()), userId: "rc_user", now: now))
        XCTAssertEqual(values["plan_status"] as? String, "trial")
        XCTAssertEqual(values["period_type"] as? String, "Trial")
        XCTAssertEqual(values["product_id"] as? String, "pro.yearly")
        XCTAssertEqual(values["localized_price"] as? String, "$39.99")
        XCTAssertEqual(values["currency_code"] as? String, "USD")
        XCTAssertEqual(values["billing_period"] as? String, "1 year")
        XCTAssertEqual(values["trial_day"] as? Int, 3)
        XCTAssertEqual(values["trial_length_days"] as? Int, 7)
        XCTAssertEqual(values["will_renew"] as? Bool, true)
        XCTAssertEqual(values["app_user_id"] as? String, "rc_user")
    }

    func testTrialDayStartsAtOneAndNeverGoesBelowIt() {
        XCTAssertEqual(PaydirtSubscriptionSnapshot.trialDay(startedAt: start, now: start), 1)
        XCTAssertEqual(PaydirtSubscriptionSnapshot.trialDay(startedAt: start, now: start.addingTimeInterval(86_399)), 1)
        XCTAssertEqual(PaydirtSubscriptionSnapshot.trialDay(startedAt: start, now: start.addingTimeInterval(86_400)), 2)
        XCTAssertEqual(PaydirtSubscriptionSnapshot.trialDay(startedAt: start, now: start.addingTimeInterval(-500)), 1)
    }

    func testPaidPlanHasNoTrialDay() throws {
        var paid = trial()
        paid.isTrial = false
        paid.usedIntroOffer = false
        let values = try XCTUnwrap(PaydirtSubscriptionSnapshot.subscription(for: .active(paid), userId: nil, now: start))
        XCTAssertEqual(values["plan_status"] as? String, "paid")
        XCTAssertEqual(values["period_type"] as? String, "Normal")
        XCTAssertNil(values["trial_day"])
        XCTAssertNil(values["app_user_id"])
    }

    func testNoSubscriptionIsReportedAndUnknownAddsNothing() {
        let none = PaydirtSubscriptionSnapshot.merge(into: ["paydirt_placement": "settings"], reading: .none, userId: "u")
        XCTAssertEqual((none?["subscription"] as? [String: Any])?["plan_status"] as? String, "none")
        XCTAssertEqual(none?["paydirt_placement"] as? String, "settings")

        XCTAssertNil(PaydirtSubscriptionSnapshot.merge(into: nil, reading: .unknown, userId: "u"))
        let unknown = PaydirtSubscriptionSnapshot.merge(into: ["a": 1], reading: .unknown, userId: "u")
        XCTAssertNil(unknown?["subscription"])
    }

    func testACancellationKeepsItsOwnDetailsAndGainsOnlyWhatItLeftOut() throws {
        let app: [String: Any] = [
            "source": "revenuecat_cancellation",
            "subscription": ["provider": "revenuecat", "product_id": "pro.yearly", "period_type": "Trial", "will_renew": false, "app_user_id": "rc_user"],
        ]
        let merged = try XCTUnwrap(PaydirtSubscriptionSnapshot.merge(into: app, reading: .active(trial()), userId: "other", now: start))
        let values = try XCTUnwrap(merged["subscription"] as? [String: Any])
        XCTAssertEqual(values["provider"] as? String, "revenuecat")
        XCTAssertEqual(values["will_renew"] as? Bool, false)
        XCTAssertEqual(values["app_user_id"] as? String, "rc_user")
        XCTAssertEqual(values["localized_price"] as? String, "$39.99")
        XCTAssertEqual(values["billing_period"] as? String, "1 year")
        XCTAssertEqual(values["trial_day"] as? Int, 1)
    }

    func testADifferentProductOrALegacyObjectIsLeftAlone() {
        let other: [String: Any] = ["subscription": ["product_id": "pro.monthly"]]
        let merged = PaydirtSubscriptionSnapshot.merge(into: other, reading: .active(trial()), userId: nil, now: start)
        XCTAssertNil((merged?["subscription"] as? [String: Any])?["localized_price"])

        let legacy: [String: Any] = ["revenuecat": ["product_id": "pro.yearly"]]
        let untouched = PaydirtSubscriptionSnapshot.merge(into: legacy, reading: .active(trial()), userId: nil, now: start)
        XCTAssertNil(untouched?["subscription"])
    }

    func testCatalogPriceStaysExactAndNoRevenueCatMeansNoIdentifier() {
        XCTAssertEqual(PaydirtSubscriptionContext.catalogPrice(Decimal(string: "39.99")!), 39.99)
        XCTAssertEqual(PaydirtSubscriptionContext.catalogPrice(Decimal(string: "6.99")!), 6.99)
        // The SDK's own tests do not link RevenueCat.
        XCTAssertNil(PaydirtRevenueCatBridge.appUserId())
    }

    func testTurningItOffSendsNothing() {
        let context = PaydirtSubscriptionContext()
        context.store(.active(trial()))
        XCTAssertNotNil(context.metadata(merging: nil, userId: nil)?["subscription"])
        context.setEnabled(false)
        XCTAssertNil(context.metadata(merging: nil, userId: nil))
        context.store(.active(trial()))
        XCTAssertEqual(context.current(), .unknown)
    }

    @MainActor
    func testAFeatureRequestIsSavedWithThePlan() {
        var records: [PendingSubmission] = []
        let store = PendingSubmissionStore(read: { records }, write: { records = $0; return true })
        let context = PaydirtSubscriptionContext()
        context.store(.active(trial()))
        let vm = PaydirtFormViewModel(
            form: PaydirtForm(id: "form", name: "Suggest a Feature", type: "feature_request", prompt: "What would help?", enabled: true),
            userId: "rc_user", metadata: ["paydirt_placement": "settings"], apiClient: QuietClient(),
            submissionStore: store, subscriptionContext: context
        )
        vm.feedbackText = "Google Photos please"
        vm.completeFeedback()

        let saved = store.load().first?.metadata
        let values = saved?["subscription"] as? [String: Any]
        XCTAssertEqual(saved?["paydirt_placement"] as? String, "settings")
        XCTAssertEqual(values?["plan_status"] as? String, "trial")
        XCTAssertEqual(values?["localized_price"] as? String, "$39.99")
        XCTAssertEqual(values?["app_user_id"] as? String, "rc_user")
    }
}
