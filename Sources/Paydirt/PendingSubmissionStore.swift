//
// PendingSubmissionStore.swift
// Local queue for failed submissions with automatic retry
//

import Foundation
import CryptoKit
import Security

struct PendingSubmission: Codable {
    let id: UUID
    let formId: String
    let userId: String?
    var conversation: [ConversationMessage]
    let metadataJSON: Data?  // Store [String: Any] as JSON Data
    let createdAt: Date
    var updatedAt: Date
    var status: String
    var snapshotVersion: Int
    var retryCount: Int

    // Convenience to decode metadata back to [String: Any]
    var metadata: [String: Any]? {
        guard let data = metadataJSON else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    init(
        id: UUID = UUID(),
        formId: String,
        userId: String?,
        conversation: [ConversationMessage],
        metadata: [String: Any]?,
        status: String = "in_progress",
        snapshotVersion: Int = 0
    ) {
        self.id = id
        self.formId = formId
        self.userId = userId
        self.conversation = conversation
        self.metadataJSON = metadata.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        self.createdAt = Date()
        self.updatedAt = Date()
        self.status = status
        self.snapshotVersion = snapshotVersion
        self.retryCount = 0
    }

    private enum CodingKeys: String, CodingKey {
        case id, formId, userId, conversation, metadataJSON, createdAt, updatedAt, status, snapshotVersion, retryCount
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        formId = try values.decode(String.self, forKey: .formId)
        userId = try values.decodeIfPresent(String.self, forKey: .userId)
        conversation = try values.decode([ConversationMessage].self, forKey: .conversation)
        metadataJSON = try values.decodeIfPresent(Data.self, forKey: .metadataJSON)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        status = try values.decodeIfPresent(String.self, forKey: .status) ?? "completed"
        snapshotVersion = try values.decodeIfPresent(Int.self, forKey: .snapshotVersion) ?? 0
        retryCount = try values.decodeIfPresent(Int.self, forKey: .retryCount) ?? 0
    }
}

class PendingSubmissionStore {
    static let shared = PendingSubmissionStore()
    private let legacyDefaultsKey = "paydirt_pending_submissions"
    private let encryptionKeyAccount = "pending-submissions-encryption-key"
    private let queue = DispatchQueue(label: "ai.paydirt.pending")

    private var acknowledgedVersions: [UUID: Int] = [:]
    private let testRead: (() -> [PendingSubmission]?)?
    private let testWrite: (([PendingSubmission]) -> Bool)?
    private let testStorageURL: URL?
    private let testEncryptionKey: (() -> SymmetricKey?)?

    /// Holds feedback while encrypted storage is unavailable, for example in an
    /// unsigned Simulator build without Keychain access. Feedback is still sent,
    /// and moves to disk once storage works, but it is never written unencrypted.
    private var heldInMemory: [PendingSubmission] = []
    private var storedQueueIsUnreadable = false

    private enum WriteResult { case written, encryptionUnavailable, failed }

    init(
        read: (() -> [PendingSubmission]?)? = nil,
        write: (([PendingSubmission]) -> Bool)? = nil,
        storageURL: URL? = nil,
        encryptionKey: (() -> SymmetricKey?)? = nil
    ) {
        testRead = read
        testWrite = write
        testStorageURL = storageURL
        testEncryptionKey = encryptionKey
        if read == nil { migrateLegacyQueueIfNeeded() }
    }

    /// A stale acknowledgment or retry must never erase/replace a newer turn.
    @discardableResult
    func save(_ submission: PendingSubmission) -> Bool {
        queue.sync {
            guard submission.snapshotVersion > (acknowledgedVersions[submission.id] ?? -1),
                  var pending = loadInternal() else { return false }
            if let existing = pending.first(where: { $0.id == submission.id }) {
                guard submission.snapshotVersion >= existing.snapshotVersion else { return false }
                if existing.status != "in_progress" {
                    guard submission.status == existing.status,
                          submission.snapshotVersion == existing.snapshotVersion,
                          submission.conversation == existing.conversation else { return false }
                } else if submission.snapshotVersion == existing.snapshotVersion {
                    guard submission.status == existing.status,
                          submission.conversation == existing.conversation else { return false }
                }
            }
            pending.removeAll { $0.id == submission.id }
            pending.append(submission)
            return persist(pending)
        }
    }

    @discardableResult
    func remove(id: UUID, snapshotVersion: Int) -> Bool {
        queue.sync {
            guard var pending = loadInternal() else { return false }
            pending.removeAll { $0.id == id && $0.snapshotVersion <= snapshotVersion }
            guard persist(pending) else { return false }
            acknowledgedVersions[id] = max(acknowledgedVersions[id] ?? -1, snapshotVersion)
            return true
        }
    }

    private func loadInternal() -> [PendingSubmission]? {
        if let testRead { return testRead() }
        let stored = loadStored()
        storedQueueIsUnreadable = stored == nil
        let heldIds = Set(heldInMemory.map(\.id))
        return (stored ?? []).filter { !heldIds.contains($0.id) } + heldInMemory
    }

    /// Returns nil when a stored queue exists but cannot be read.
    private func loadStored() -> [PendingSubmission]? {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return []
        }

        guard let encryptedData = try? Data(contentsOf: storageURL),
              let key = loadOrCreateEncryptionKey(),
              let sealedBox = try? AES.GCM.SealedBox(combined: encryptedData),
              let data = try? AES.GCM.open(sealedBox, using: key),
              let submissions = try? JSONDecoder().decode([PendingSubmission].self, from: data)
        else {
            PaydirtLogger.shared.error("Queue", "Could not decrypt pending submissions; encrypted data was preserved")
            return nil
        }
        return submissions
    }

    func load() -> [PendingSubmission] {
        queue.sync { loadInternal() ?? [] }
    }

    /// Call after `loadInternal()`, which detects an unreadable stored queue.
    private func persist(_ submissions: [PendingSubmission]) -> Bool {
        if let testWrite { return testWrite(submissions) }
        // Never overwrite an encrypted queue that could not be read.
        let result = storedQueueIsUnreadable ? .encryptionUnavailable : writeEncrypted(submissions)
        switch result {
        case .written:
            heldInMemory = []
            return true
        case .encryptionUnavailable:
            heldInMemory = submissions
            PaydirtLogger.shared.warning("Queue", "Encrypted storage is unavailable; feedback is held in memory until it is sent")
            return true
        case .failed:
            return false
        }
    }

    private func writeEncrypted(_ submissions: [PendingSubmission]) -> WriteResult {
        do {
            if submissions.isEmpty {
                if FileManager.default.fileExists(atPath: storageURL.path) {
                    try FileManager.default.removeItem(at: storageURL)
                }
                return .written
            }

            guard let key = loadOrCreateEncryptionKey() else {
                return .encryptionUnavailable
            }

            try FileManager.default.createDirectory(
                at: storageDirectoryURL,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )

            let data = try JSONEncoder().encode(submissions)
            let sealed = try AES.GCM.seal(data, using: key)
            guard let encryptedData = sealed.combined else {
                return .failed
            }
            try encryptedData.write(
                to: storageURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            return .written
        } catch {
            PaydirtLogger.shared.error("Queue", "Encrypted queue write failed: \(error.localizedDescription)")
            return .failed
        }
    }

    private var storageDirectoryURL: URL {
        testStorageURL?.deletingLastPathComponent() ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Paydirt", isDirectory: true)
    }

    private var storageURL: URL {
        testStorageURL ?? storageDirectoryURL.appendingPathComponent("pending-submissions.dat")
    }

    private func migrateLegacyQueueIfNeeded() {
        queue.sync {
            guard let legacyData = UserDefaults.standard.data(forKey: legacyDefaultsKey),
                  let submissions = try? JSONDecoder().decode([PendingSubmission].self, from: legacyData)
            else {
                return
            }

            // Keep the legacy copy until it is safely on disk.
            if writeEncrypted(submissions) == .written {
                UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
                PaydirtLogger.shared.info("Queue", "Migrated pending submissions to encrypted storage")
            }
        }
    }

    private func loadOrCreateEncryptionKey() -> SymmetricKey? {
        if let testEncryptionKey { return testEncryptionKey() }
        if let storedKey = loadEncryptionKey() {
            return SymmetricKey(data: storedKey)
        }

        let newKey = SymmetricKey(size: .bits256)
        let keyData = newKey.withUnsafeBytes { Data($0) }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ai.paydirt.sdk",
            kSecAttrAccount as String: encryptionKeyAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: keyData,
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess {
            return SymmetricKey(data: keyData)
        }

        if status == errSecDuplicateItem, let storedKey = loadEncryptionKey() {
            return SymmetricKey(data: storedKey)
        }

        PaydirtLogger.shared.error("Queue", "Could not create encryption key (status \(status))")
        return nil
    }

    private func loadEncryptionKey() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ai.paydirt.sdk",
            kSecAttrAccount as String: encryptionKeyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            return nil
        }
        return item as? Data
    }

    func retryPending(using apiClient: any PaydirtConversationClient) async {
        let pending = load()
        guard !pending.isEmpty else { return }

        PaydirtLogger.shared.info("Queue", "Retrying \(pending.count) pending submissions")

        for var submission in pending {
            if submission.status == "in_progress" {
                // A restart is not a finish action. Expire interrupted drafts after
                // seven days; never promote them to completed feedback.
                if Date().timeIntervalSince(submission.updatedAt) > 7 * 24 * 60 * 60 {
                    remove(id: submission.id, snapshotVersion: submission.snapshotVersion)
                }
                continue
            }

            do {
                try await apiClient.submitResponse(
                    submissionId: submission.id,
                    formId: submission.formId,
                    userId: submission.userId,
                    conversation: submission.conversation,
                    metadata: submission.metadata,
                    status: submission.status,
                    snapshotVersion: submission.snapshotVersion
                )
                if submission.status == "completed" || submission.status == "abandoned" {
                    remove(id: submission.id, snapshotVersion: submission.snapshotVersion)
                }
                PaydirtLogger.shared.info("Queue", "Retry succeeded: \(submission.id)")
            } catch {
                submission.retryCount += 1
                save(submission)
                PaydirtLogger.shared.warning(
                    "Queue",
                    "Retry \(submission.retryCount) failed; encrypted submission remains queued: \(submission.id)"
                )
            }
        }
    }
}
