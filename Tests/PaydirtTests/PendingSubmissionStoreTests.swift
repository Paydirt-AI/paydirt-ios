import CryptoKit
import XCTest
@testable import Paydirt

/// Exercises the real encrypted queue with an injected key and location.
final class PendingSubmissionStoreTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("pending-submissions.dat") }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("paydirt_store_\(UUID())", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func snapshot(id: UUID = UUID(), version: Int = 1, status: String = "in_progress") -> PendingSubmission {
        PendingSubmission(id: id, formId: "form", userId: nil,
                          conversation: [ConversationMessage(role: "user", content: "Answer", input_type: "text")],
                          metadata: nil, status: status, snapshotVersion: version)
    }

    private func store(_ key: @escaping () -> SymmetricKey?) -> PendingSubmissionStore {
        PendingSubmissionStore(storageURL: file, encryptionKey: key)
    }

    func testWithoutKeychainFeedbackIsHeldAndNeverWrittenToDisk() {
        let store = store { nil }
        let id = UUID()
        XCTAssertTrue(store.save(snapshot(id: id, version: 1)))
        XCTAssertTrue(store.save(snapshot(id: id, version: 2, status: "completed")))
        XCTAssertFalse(store.save(snapshot(id: id, version: 1)))
        XCTAssertEqual(store.load().map(\.status), ["completed"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(store.remove(id: id, snapshotVersion: 2))
        XCTAssertTrue(store.load().isEmpty)
    }

    func testHeldFeedbackMovesToDiskWhenKeychainReturns() {
        var key: SymmetricKey?
        let first = store { key }
        XCTAssertTrue(first.save(snapshot()))
        key = SymmetricKey(size: .bits256)
        XCTAssertTrue(first.save(snapshot()))
        XCTAssertEqual(first.load().count, 2)
        XCTAssertEqual(store { key }.load().count, 2)
    }

    func testUnreadableQueueIsPreservedWithoutBlockingNewFeedback() throws {
        let oldKey = SymmetricKey(size: .bits256)
        XCTAssertTrue(store { oldKey }.save(snapshot()))
        let original = try Data(contentsOf: file)

        // Same state as a phone restored from backup: the file moves, the key does not.
        let newKey = SymmetricKey(size: .bits256)
        let restored = store { newKey }
        let id = UUID()
        XCTAssertTrue(restored.save(snapshot(id: id)))
        XCTAssertEqual(restored.load().map(\.id), [id])
        XCTAssertTrue(restored.remove(id: id, snapshotVersion: 1))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testDiskFailureIsStillReported() throws {
        // A regular file where the folder should be makes the write fail.
        try Data().write(to: folder)
        let key = SymmetricKey(size: .bits256)
        XCTAssertFalse(store { key }.save(snapshot()))
    }

    func testLegacyQueueIsKeptUntilItIsOnDisk() throws {
        let legacy = "paydirt_pending_submissions"
        let previous = UserDefaults.standard.data(forKey: legacy)
        defer { UserDefaults.standard.set(previous, forKey: legacy) }
        UserDefaults.standard.set(try JSONEncoder().encode([snapshot()]), forKey: legacy)

        _ = store { nil }
        XCTAssertNotNil(UserDefaults.standard.data(forKey: legacy))

        let key = SymmetricKey(size: .bits256)
        XCTAssertEqual(store { key }.load().count, 1)
        XCTAssertNil(UserDefaults.standard.data(forKey: legacy))
    }
}
