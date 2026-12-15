import CloudKit
import CryptoKit
import Foundation

struct CloudBatch: Sendable {
    let records: [String: Data]
    let token: Data?
}

// One private zone for entry snapshots, another for on-demand media.
// Identities and cursors are per iCloud account. No cloud API is called in unsigned builds.
actor CloudVault {
    enum Failure: LocalizedError {
        case unavailable, changedAccount, invalidObject, resetKeys

        var errorDescription: String? {
            switch self {
            case .unavailable: "当前无法使用 iCloud，本机日记仍可正常读写。"
            case .changedAccount: "iCloud 账号已变更，请重新确认同步。"
            case .invalidObject: "无法读取一份云端记录，本机原文已保留。"
            case .resetKeys: "iCloud 钥匙串已重置，原来的云端记录无法解密。本机数据已保留。"
            }
        }
    }

    private enum Zone: String {
        case entries = "EntriesV1"
        case media = "MediaV1"

        init(key: String) throws {
            if key.hasPrefix("entry-"), key.utf8.count == 70, key.dropFirst(6).allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                self = .entries
            } else if key.hasPrefix("media-"), UUID(uuidString: String(key.dropFirst(6))) != nil {
                self = .media
            } else {
                throw Failure.invalidObject
            }
        }

        // A sign-in change while CloudKit is dispatching a request must not
        // redirect a write into the next account's private diary zone.
        func id(account: String) -> CKRecordZone.ID {
            .init(zoneName: rawValue + "-" + account, ownerName: CKCurrentUserDefaultName)
        }
    }

    private let container: CKContainer?
    private var account: String?
    private var prepared: Set<CKRecordZone.ID> = []

    init(containerID: String? = Bundle.main.object(forInfoDictionaryKey: "DiaryCloudContainer") as? String) {
        guard let containerID, containerID.hasPrefix("iCloud."), !containerID.contains("$") else {
            container = nil
            return
        }
        container = CKContainer(identifier: containerID)
    }

    func available() async -> Bool {
        guard let container else { return false }
        return (try? await container.accountStatus()) == .available
    }

    private func identity() async throws -> String {
        guard let container else { throw Failure.unavailable }
        let name = try await container.userRecordID().recordName
        let seed = (container.containerIdentifier ?? "") + ":" + name
        return SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func accountID() async throws -> String {
        let current = try await identity()
        if current != account { prepared.removeAll() }
        account = current
        return current
    }

    private func verify(_ expected: String) async throws {
        try Task.checkCancellation()
        guard try await identity() == expected, account == expected else { throw Failure.changedAccount }
    }

    private func access<T: Sendable>(
        _ zone: Zone, operation: (CKDatabase, CKRecordZone.ID) async throws -> T
    ) async throws -> T {
        guard let container, let expected = account else { throw Failure.unavailable }
        let database = container.privateCloudDatabase
        let zoneID = zone.id(account: expected)
        for attempt in 0...1 {
            do {
                try await verify(expected)
                if !prepared.contains(zoneID) {
                    do {
                        _ = try await database.recordZone(for: zoneID)
                    } catch let error as CKError where error.code == .zoneNotFound {
                        guard error.userInfo[CKErrorUserDidResetEncryptedDataKey] == nil else {
                            throw Failure.resetKeys
                        }
                        try await verify(expected)
                        _ = try await database.save(CKRecordZone(zoneID: zoneID))
                    }
                    try await verify(expected)
                    prepared.insert(zoneID)
                }
                let result = try await operation(database, zoneID)
                try await verify(expected)
                return result
            } catch let error as CKError {
                if error.userInfo[CKErrorUserDidResetEncryptedDataKey] != nil { throw Failure.resetKeys }
                if error.code == .zoneNotFound { prepared.remove(zoneID) }
                let retryable: Set<CKError.Code> = [.networkFailure, .serviceUnavailable, .zoneBusy, .requestRateLimited]
                let delay = error.retryAfterSeconds ?? 1
                guard attempt == 0, retryable.contains(error.code), (0...20).contains(delay) else { throw error }
                try await Task.sleep(for: .seconds(delay))
            }
        }
        throw Failure.unavailable
    }

    func put(_ data: Data, id: String) async throws {
        let zone = try Zone(key: id)
        guard container != nil, account != nil else { throw Failure.unavailable }
        // Private CKAsset content is encrypted by CloudKit with the user's iCloud Keychain.
        // A one-byte encrypted discriminator also handles inline ↔ asset replacements.
        let useAsset = zone == .media || data.count > 128 * 1024
        let file = URL.temporaryDirectory.appending(path: "upload-" + UUID().uuidString)
        defer { if useAsset { try? FileManager.default.removeItem(at: file) } }
        if useAsset { try data.write(to: file, options: [.atomic, .completeFileProtection]) }
        try await access(zone) { database, zoneID in
            let key = CKRecord.ID(recordName: id, zoneID: zoneID)
            let record = CKRecord(recordType: "DiaryObject", recordID: key)
            if useAsset {
                record.encryptedValues["payload"] = Data([1]) as NSData
                record["file"] = CKAsset(fileURL: file)
            } else {
                record.encryptedValues["payload"] = (Data([0]) + data) as NSData
                record["file"] = nil
            }
            let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            guard let saved = result.saveResults[key] else { throw Failure.invalidObject }
            _ = try saved.get()
        }
    }

    static func bytes(of record: CKRecord) throws -> Data {
        guard let payload = record.encryptedValues["payload"] as? Data else { throw Failure.invalidObject }
        if payload.first == 0 { return Data(payload.dropFirst()) }
        guard payload == Data([1]), let url = (record["file"] as? CKAsset)?.fileURL else {
            throw Failure.invalidObject
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func fetch(id: String) async throws -> Data? {
        let zone = try Zone(key: id)
        return try await access(zone) { database, zoneID in
            let key = CKRecord.ID(recordName: id, zoneID: zoneID)
            do {
                return try Self.bytes(of: await database.record(for: key))
            } catch let error as CKError where error.code == .unknownItem {
                return nil
            }
        }
    }

    func changes(since token: Data?) async throws -> CloudBatch {
        let start = token.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        return try await access(.entries) { database, zoneID in
            var cursor = start
            var result = [String: Data]()
            var canRestart = true
            repeat {
                try Task.checkCancellation()
                do {
                    let page = try await database.recordZoneChanges(
                        inZoneWith: zoneID, since: cursor, resultsLimit: 80
                    )
                    for (key, item) in page.modificationResultsByID {
                        guard try Zone(key: key.recordName) == .entries else { throw Failure.invalidObject }
                        result[key.recordName] = try Self.bytes(of: item.get().record)
                    }
                    cursor = page.changeToken
                    if !page.moreComing {
                        let next = try NSKeyedArchiver.archivedData(
                            withRootObject: page.changeToken, requiringSecureCoding: true
                        )
                        return CloudBatch(records: result, token: next)
                    }
                } catch let error as CKError where error.code == .changeTokenExpired && canRestart {
                    canRestart = false
                    cursor = nil
                    result.removeAll()
                }
            } while true
        }
    }
}
