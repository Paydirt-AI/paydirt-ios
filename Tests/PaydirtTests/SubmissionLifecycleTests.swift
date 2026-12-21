import XCTest
@testable import Paydirt

private final class MemoryQueue {
    var records: [PendingSubmission] = []
    var failWrites = false
    lazy var store = PendingSubmissionStore(read: { self.records }, write: {
        guard !self.failWrites else { return false }
        self.records = $0
        return true
    })
}

private actor StubClient: PaydirtConversationClient {
    var transcriptionFailures = 0
    var followUpFailures = 0
    var transcriptionCalls = 0
    var followUpCalls = 0
    var statuses: [String] = []
    var submissionSucceeds = false
    var delayedTranscription: CheckedContinuation<String, Never>?
    var holdTranscription = false
    var completeInterview = false

    func configure(transcriptionFailures: Int = 0, followUpFailures: Int = 0, holdTranscription: Bool = false, completeInterview: Bool = false) {
        self.transcriptionFailures = transcriptionFailures
        self.followUpFailures = followUpFailures
        self.holdTranscription = holdTranscription
        self.completeInterview = completeInterview
    }
    func sendMessage(formId: String, message: String, conversationHistory: [ConversationMessage], previousResponseId: String?, appContext: String?) async throws -> FollowUpResponse {
        followUpCalls += 1
        if followUpFailures > 0 { followUpFailures -= 1; throw URLError(.notConnectedToInternet) }
        if completeInterview {
            return FollowUpResponse(follow_up_question: "Thanks, that's everything.", is_complete: true, response_id: "closing")
        }
        return FollowUpResponse(follow_up_question: "Anything else?", is_complete: false, response_id: "follow-up")
    }
    func submitResponse(submissionId: UUID, formId: String, userId: String?, conversation: [ConversationMessage], metadata: [String: Any]?, status: String, snapshotVersion: Int) async throws {
        statuses.append(status)
        if !submissionSucceeds { throw URLError(.notConnectedToInternet) }
    }
    func transcribeAudio(audioData: Data) async throws -> String {
        transcriptionCalls += 1
        if transcriptionFailures > 0 { transcriptionFailures -= 1; throw URLError(.notConnectedToInternet) }
        if holdTranscription { return await withCheckedContinuation { delayedTranscription = $0 } }
        return "Please add calendar sync."
    }
    func releaseTranscription() { delayedTranscription?.resume(returning: "A late answer"); delayedTranscription = nil }
}

final class SubmissionLifecycleTests: XCTestCase {
    private func snapshot(id: UUID = UUID(), version: Int, status: String = "in_progress") -> PendingSubmission {
        PendingSubmission(id: id, formId: "form", userId: nil,
                          conversation: [ConversationMessage(role: "user", content: "Answer", input_type: "text")],
                          metadata: nil, status: status, snapshotVersion: version)
    }

    func testStaleAcknowledgmentAndRetryPreserveNewestSnapshot() {
        let memory = MemoryQueue()
        let id = UUID()
        XCTAssertTrue(memory.store.save(snapshot(id: id, version: 1)))
        XCTAssertTrue(memory.store.save(snapshot(id: id, version: 2, status: "completed")))
        XCTAssertTrue(memory.store.remove(id: id, snapshotVersion: 1))
        XCTAssertEqual(memory.store.load().first?.snapshotVersion, 2)
        XCTAssertFalse(memory.store.save(snapshot(id: id, version: 1)))
        XCTAssertEqual(memory.store.load().first?.status, "completed")
        XCTAssertTrue(memory.store.remove(id: id, snapshotVersion: 2))
        XCTAssertFalse(memory.store.save(snapshot(id: id, version: 2, status: "completed")))
        XCTAssertTrue(memory.store.load().isEmpty)
    }

    func testTerminalSnapshotRejectsLaterDraftAndDifferentTranscript() {
        let memory = MemoryQueue()
        let id = UUID()
        XCTAssertTrue(memory.store.save(snapshot(id: id, version: 2, status: "completed")))
        XCTAssertFalse(memory.store.save(snapshot(id: id, version: 3)))
        var conflict = snapshot(id: id, version: 2, status: "completed")
        conflict.conversation = [ConversationMessage(role: "user", content: "Different", input_type: "text")]
        XCTAssertFalse(memory.store.save(conflict))
    }

    func testPersistenceFailureDoesNotAcknowledgeRemoval() {
        let memory = MemoryQueue()
        let submission = snapshot(version: 1, status: "completed")
        XCTAssertTrue(memory.store.save(submission))
        memory.failWrites = true
        XCTAssertFalse(memory.store.remove(id: submission.id, snapshotVersion: 1))
        XCTAssertEqual(memory.store.load().count, 1)
        memory.failWrites = false
        XCTAssertTrue(memory.store.save(submission))
    }

    func testRelaunchNeverCompletesDraft() async {
        let memory = MemoryQueue()
        XCTAssertTrue(memory.store.save(snapshot(version: 3)))
        let client = StubClient()
        await memory.store.retryPending(using: client)
        let statuses = await client.statuses
        XCTAssertEqual(statuses, [])
        XCTAssertEqual(memory.store.load().first?.status, "in_progress")
    }

    @MainActor
    private func model(_ memory: MemoryQueue, _ client: StubClient, submitted: ((PaydirtSubmissionResult) -> Void)? = nil) -> PaydirtFormViewModel {
        PaydirtFormViewModel(form: PaydirtForm(id: "form", name: "Test", type: "cancellation", prompt: "Why?", enabled: true), userId: nil, metadata: nil, apiClient: client, submissionStore: memory.store, onSubmission: submitted)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for lifecycle transition")
    }

    @MainActor
    func testExplicitFinishPersistsOnceAndAbandonDoesNotPromoteEditorDraft() async {
        let memory = MemoryQueue(), client = StubClient()
        var callbacks = 0
        let vm = model(memory, client, submitted: { _ in callbacks += 1 })
        vm.feedbackText = "My answer"
        vm.completeFeedback()
        vm.completeFeedback()
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(memory.store.load().first?.status, "completed")
        XCTAssertEqual(memory.store.load().first?.conversation.filter { $0.role == "user" }.count, 1)

        let otherMemory = MemoryQueue()
        let other = model(otherMemory, client)
        other.feedbackText = "Unsent draft"
        other.dismissWithError()
        XCTAssertEqual(otherMemory.store.load().first?.status, "abandoned")
        XCTAssertFalse(otherMemory.store.load().first!.conversation.contains { $0.role == "user" })
    }

    @MainActor
    func testFailedFinishStaysOpenAndRetryDoesNotDuplicateAnswer() async {
        let memory = MemoryQueue(), client = StubClient()
        var callbacks = 0
        let vm = model(memory, client, submitted: { _ in callbacks += 1 })
        memory.failWrites = true
        vm.feedbackText = "Keep this answer"
        vm.completeFeedback()
        XCTAssertEqual(callbacks, 0)
        XCTAssertNotNil(vm.networkError)
        memory.failWrites = false
        vm.retryLastAction()
        await waitUntil { callbacks == 1 }
        XCTAssertEqual(memory.store.load().first?.conversation.filter { $0.role == "user" }.count, 1)
        XCTAssertEqual(memory.store.load().first?.status, "completed")
    }

    @MainActor
    func testEmptyFinishDoesNotComplete() {
        let memory = MemoryQueue(), client = StubClient()
        var callbacks = 0
        let vm = model(memory, client, submitted: { _ in callbacks += 1 })
        vm.feedbackText = " \n "
        vm.completeFeedback()
        XCTAssertEqual(callbacks, 0)
        XCTAssertEqual(memory.store.load().first?.status, "abandoned")
    }

    @MainActor
    func testTranscriptionRetryRetainsAudioAndFollowupRetryDoesNotRetranscribe() async throws {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(transcriptionFailures: 1, followUpFailures: 1)
        let vm = model(memory, client)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("paydirt_test_\(UUID()).m4a")
        try Data("fake recording consumed only by stub".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        vm.processRecording(at: file)
        await waitUntil { !vm.isLoading }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        vm.retryLastAction()
        await waitUntil { !vm.isLoading }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNotNil(vm.networkError)
        vm.retryLastAction()
        await waitUntil { !vm.isLoading }
        let transcriptionCalls = await client.transcriptionCalls
        XCTAssertEqual(transcriptionCalls, 2)
        XCTAssertEqual(memory.store.load().first?.conversation.filter { $0.role == "user" }.count, 1)
        XCTAssertNil(vm.networkError)
    }

    @MainActor
    func testLateTranscriptionCannotAppendAfterAbandon() async throws {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(holdTranscription: true)
        let vm = model(memory, client)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("paydirt_test_\(UUID()).m4a")
        try Data("stub".utf8).write(to: file)
        vm.processRecording(at: file)
        for _ in 0..<100 {
            if await client.delayedTranscription != nil { break }
            await Task.yield()
        }
        vm.abandonFeedback()
        await client.releaseTranscription()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(memory.store.load().first?.status, "abandoned")
        XCTAssertFalse(memory.store.load().first!.conversation.contains { $0.role == "user" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
    @MainActor
    func testVoicePersistenceFailureRetainsRecordingAndRetriesAcceptedText() async throws {
        let memory = MemoryQueue(), client = StubClient()
        let vm = model(memory, client)
        memory.failWrites = true
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("paydirt_test_\(UUID()).m4a")
        try Data("stub".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        vm.processRecording(at: file)
        await waitUntil { !vm.isLoading }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNotNil(vm.networkError)
        memory.failWrites = false
        vm.retryLastAction()
        await waitUntil { !vm.isLoading }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let transcriptionCalls = await client.transcriptionCalls
        XCTAssertEqual(transcriptionCalls, 1)
        XCTAssertEqual(memory.store.load().first?.conversation.filter { $0.role == "user" }.count, 1)
    }

    @MainActor
    func testErrorDismissAfterAcceptedAnswerKeepsTheAnswer() async {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(followUpFailures: 1)
        var callbacks = 0
        let vm = model(memory, client, submitted: { _ in callbacks += 1 })
        vm.feedbackText = "An accepted answer"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }
        XCTAssertNotNil(vm.networkError)
        // The follow-up failed, but the answer was accepted: dismissing sends it.
        vm.dismissWithError()
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(memory.store.load().first?.status, "completed")
        XCTAssertEqual(memory.store.load().first?.conversation.filter { $0.role == "user" }.map(\.content), ["An accepted answer"])
        await memory.store.retryPending(using: client)
        let statuses = await client.statuses
        XCTAssertTrue(statuses.contains("completed"))
        XCTAssertFalse(statuses.contains("abandoned"))
    }

    @MainActor
    func testCompletingReplyShowsClosingTextThenFinishesOnceViaFinishPath() async {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(completeInterview: true)
        var submissions = 0, completions = 0
        let vm = model(memory, client, submitted: { _ in submissions += 1 })
        vm.onCompletion = { _ in completions += 1 }
        vm.autoFinishDelayNanoseconds = 600_000_000
        vm.feedbackText = "Too expensive"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }

        // Closing text is shown like a question, and the form is still open.
        XCTAssertEqual(vm.currentQuestion, "Thanks, that's everything.")
        XCTAssertTrue(vm.isInterviewComplete)
        XCTAssertEqual(submissions, 0)

        // No further answers or recordings after is_complete.
        vm.startRecording()
        XCTAssertFalse(vm.isRecording)
        vm.feedbackText = "One more thing"
        vm.processTextFeedback()
        let followUpCalls = await client.followUpCalls
        XCTAssertEqual(followUpCalls, 1)
        vm.feedbackText = ""

        await waitUntil { completions == 1 }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(completions, 1)
        let saved = memory.store.load().first
        XCTAssertEqual(saved?.status, "completed")
        XCTAssertEqual(saved?.conversation.last?.content, "Thanks, that's everything.")
        XCTAssertEqual(saved?.conversation.filter { $0.role == "user" }.count, 1)
    }

    @MainActor
    func testManualFinishBeforeAutoFinishCompletesOnce() async {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(completeInterview: true)
        var submissions = 0, completions = 0
        let vm = model(memory, client, submitted: { _ in submissions += 1 })
        vm.onCompletion = { _ in completions += 1 }
        vm.autoFinishDelayNanoseconds = 300_000_000
        vm.feedbackText = "Missing a feature"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }
        vm.completeFeedback()
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(memory.store.load().first?.status, "completed")
    }

    @MainActor
    func testDismissDuringThankYouCompletesOnceViaFinishPath() async {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(completeInterview: true)
        var submissions = 0, completions = 0, dismissals = 0
        let vm = model(memory, client, submitted: { _ in submissions += 1 })
        vm.onCompletion = { _ in completions += 1 }
        vm.onDismiss = { dismissals += 1 }
        vm.autoFinishDelayNanoseconds = 300_000_000
        vm.feedbackText = "Not using it"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }
        XCTAssertTrue(vm.isInterviewComplete)

        // Outside tap, then the view disappearing, then the auto-finish timer.
        vm.abandonFeedback()
        vm.abandonFeedback()
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(dismissals, 0)
        let saved = memory.store.load().first
        XCTAssertEqual(saved?.status, "completed")
        XCTAssertEqual(saved?.conversation.last?.content, "Thanks, that's everything.")
    }

    @MainActor
    func testDismissDuringThankYouDropsUnacceptedDraft() async {
        let memory = MemoryQueue(), client = StubClient()
        await client.configure(completeInterview: true)
        let vm = model(memory, client)
        vm.autoFinishDelayNanoseconds = 5_000_000_000
        vm.feedbackText = "Too expensive"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }
        vm.feedbackText = "typed after the closing line"
        vm.abandonFeedback()
        let saved = memory.store.load().first
        XCTAssertEqual(saved?.status, "completed")
        XCTAssertEqual(saved?.conversation.filter { $0.role == "user" }.map(\.content), ["Too expensive"])
    }

    @MainActor
    func testClosingAfterAnAnswerCompletesWithTheAnswersGiven() async {
        let memory = MemoryQueue(), client = StubClient()
        var submissions = 0
        let vm = model(memory, client, submitted: { _ in submissions += 1 })
        vm.feedbackText = "Not using it"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }
        XCTAssertFalse(vm.isInterviewComplete)
        // The person ends the form by closing it; there is no Finish button.
        vm.feedbackText = "typed but never submitted"
        vm.abandonFeedback()
        vm.abandonFeedback()
        XCTAssertEqual(submissions, 1)
        let saved = memory.store.load().first
        XCTAssertEqual(saved?.status, "completed")
        XCTAssertEqual(saved?.conversation.filter { $0.role == "user" }.map(\.content), ["Not using it"])
    }

    @MainActor
    func testClosingBeforeAnyAnswerAbandons() async {
        let memory = MemoryQueue(), client = StubClient()
        var submissions = 0
        let vm = model(memory, client, submitted: { _ in submissions += 1 })
        vm.feedbackText = "typed but never submitted"
        vm.abandonFeedback()
        XCTAssertEqual(submissions, 0)
        XCTAssertEqual(memory.store.load().first?.status, "abandoned")
        XCTAssertFalse(memory.store.load().first!.conversation.contains { $0.role == "user" })
    }

    @MainActor
    func testIncompleteReplyDoesNotAutoFinish() async {
        let memory = MemoryQueue(), client = StubClient()
        var submissions = 0
        let vm = model(memory, client, submitted: { _ in submissions += 1 })
        vm.autoFinishDelayNanoseconds = 100_000_000
        vm.feedbackText = "Too expensive"
        vm.processTextFeedback()
        await waitUntil { !vm.isLoading }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(vm.isInterviewComplete)
        XCTAssertEqual(vm.currentQuestion, "Anything else?")
        XCTAssertEqual(submissions, 0)
    }
}
