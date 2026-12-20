import CloudKit
import CryptoKit
import Foundation

struct CloudBatch: Sendable {
    let records: [String: CloudPayload]
    let token: Data?
    var more = false
}

typealias CloudResults<T> = [String: Result<T, Error>]

private extension CKError {
    // CKError.h defines the zone-not-found flag as an NSNumber boolean.
    var encryptedDataWasReset: Bool {
        (userInfo[CKErrorUserDidResetEncryptedDataKey] as? NSNumber)?.boolValue == true
    }
}

protocol JournalCloud: Actor {
    func available() async -> Bool
    func invalidate()
    func enroll(_ cipher: CloudCipher) async throws
    func missingMedia(_ ids: [String]) async throws -> Set<String>
    func accountID() async throws -> String
    func verifier() async throws -> Data?
    func changes(since token: Data?, legacy: Bool) async throws -> CloudBatch
    func save(_ objects: [String: CloudPayload]) async throws -> CloudResults<Void>
    func fetch(_ ids: [String], legacy: Bool) async throws -> CloudResults<CloudPayload>
}

// New writes go only to V2. Old zones remain readable during migration.
actor CloudVault: JournalCloud {
    enum Failure: LocalizedError {
        case unavailable, changedAccount, invalidObject, resetKeys, invalidSecret, expiredToken, exists

        var errorDescription: String? {
            switch self {
            case .unavailable: "当前无法使用 iCloud，本机日记仍可正常读写。"
            case .changedAccount: "iCloud 账号已变更，请重新确认同步。"
            case .invalidObject: "云端记录未能通过校验，本机原文已保留。"
            case .resetKeys: "云端密钥或分区已重置，已暂停同步并保留本机数据。"
            case .invalidSecret: "同步恢复密钥与此账号不符，请核对后重试。"
            case .expiredToken: "同步记录已过期，将重新核对云端日记。"
            case .exists: "另一台设备已完成设置，请使用它的同步恢复密钥。"
            }
        }
    }

    private enum Zone: String {
        case entries = "EntriesV2"
        case media = "MediaV2"
        case oldEntries = "EntriesV1"
        case oldMedia = "MediaV1"

        init(key: String, legacy: Bool = false) throws {
            if key.hasPrefix("entry-"), key.utf8.count == 70, key.dropFirst(6).allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                self = legacy ? .oldEntries : .entries
            } else if key.hasPrefix("media-"), UUID(uuidString: String(key.dropFirst(6))) != nil {
                self = legacy ? .oldMedia : .media
            } else {
                throw Failure.invalidObject
            }
        }

        func id(account: String) -> CKRecordZone.ID {
            .init(zoneName: rawValue + "-" + account, ownerName: CKCurrentUserDefaultName)
        }
    }

    private let container: CKContainer?
    private var account: String?
    private var revision = 0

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

    func invalidate() {
        account = nil
        revision &+= 1
    }

    private func identity() async throws -> String {
        guard let container else { throw Failure.unavailable }
        let name = try await container.userRecordID().recordName
        let seed = (container.containerIdentifier ?? "") + ":" + name
        return SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func accountID() async throws -> String {
        let ticket = revision
        let current = try await identity()
        try Task.checkCancellation()
        guard ticket == revision else { throw Failure.changedAccount }
        if current != account { invalidate() }
        account = current
        return current
    }

    private func verify(_ expected: String, _ ticket: Int) async throws {
        try Task.checkCancellation()
        guard try await identity() == expected, account == expected, ticket == revision else { throw Failure.changedAccount }
        try Task.checkCancellation()
    }

    static func delay(for error: Error, attempt: Int) -> Double? {
        guard attempt < 3, let value = error as? CKError,
              [.networkFailure, .networkUnavailable, .serviceUnavailable, .zoneBusy, .requestRateLimited].contains(value.code)
        else { return nil }
        let wait = value.retryAfterSeconds ?? Double(1 << attempt)
        return wait.isFinite && wait >= 0 ? wait : nil
    }

    // Verify identity on the two sides of a batch, never inside its item loop.
    private func access<T: Sendable>(
        _ zone: Zone, operation: (CKDatabase, CKRecordZone.ID) async throws -> T
    ) async throws -> T {
        guard let container, let expected = account else { throw Failure.unavailable }
        let ticket = revision
        let database = container.privateCloudDatabase
        let zoneID = zone.id(account: expected)
        var attempt = 0
        while true {
            do {
                try await verify(expected, ticket)
                let result = try await operation(database, zoneID)
                try await verify(expected, ticket)
                return result
            } catch let error as CKError {
                if error.encryptedDataWasReset { throw Failure.resetKeys }
                if error.code == .changeTokenExpired { throw Failure.expiredToken }
                guard let wait = Self.delay(for: error, attempt: attempt) else { throw error }
                attempt += 1
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    func verifier() async throws -> Data? {
        do {
            return try await access(.entries) { database, zoneID in
                let key = CKRecord.ID(recordName: CloudCipher.verifierID, zoneID: zoneID)
                do {
                    let record = try await database.record(for: key)
                    guard case let .inline(data) = try Self.payload(record) else { throw Failure.invalidObject }
                    return data
                } catch let error as CKError where error.code == .unknownItem {
                    // Never generate a replacement key over an existing library.
                    let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: nil,
                                                                    desiredKeys: [], resultsLimit: 1)
                    guard page.modificationResultsByID.isEmpty, !page.moreComing else { throw Failure.resetKeys }
                    return nil
                }
            }
        } catch let error as CKError where error.code == .zoneNotFound { return nil }
    }

    func enroll(_ cipher: CloudCipher) async throws {
        guard cipher.account == account else { throw Failure.changedAccount }
        if let existing = try await verifier() {
            try cipher.confirm(existing)
            return
        }
        for zone in [Zone.media, .entries] {
            try await access(zone) { database, zoneID in
                do {
                    _ = try await database.recordZone(for: zoneID)
                } catch let error as CKError where error.code == .zoneNotFound {
                    guard !error.encryptedDataWasReset else { throw Failure.resetKeys }
                    try Task.checkCancellation()
                    _ = try await database.save(CKRecordZone(zoneID: zoneID))
                }
            }
        }
        try await access(.entries) { database, zoneID in
            let key = CKRecord.ID(recordName: CloudCipher.verifierID, zoneID: zoneID)
            let record = Self.record(.inline(try cipher.verifier()), key: key)
            do {
                let result = try await database.modifyRecords(saving: [record], deleting: [],
                                                              savePolicy: .ifServerRecordUnchanged, atomically: false)
                guard let status = result.saveResults[key] else { throw Failure.invalidObject }
                _ = try status.get()
            } catch let error as CKError where error.code == .serverRecordChanged {
                throw Failure.exists
            }
        }
        guard let proof = try await verifier() else { throw Failure.resetKeys }
        try cipher.confirm(proof)
    }

    // CKAsset isn't an encryptedValues field. CloudKit's private asset protection
    // is additional to the authenticated ciphertext produced on this device.
    static func record(_ payload: CloudPayload, key: CKRecord.ID) -> CKRecord {
        let record = CKRecord(recordType: "DiaryObject", recordID: key)
        switch payload {
        case let .inline(bytes):
            record.encryptedValues["payload"] = (Data([2]) + bytes) as NSData
            record["file"] = nil
        case let .asset(asset):
            record.encryptedValues["payload"] = Data([3]) as NSData
            record["file"] = CKAsset(fileURL: asset.url)
        }
        return record
    }

    static func payload(_ record: CKRecord, legacy: Bool = false) throws -> CloudPayload {
        guard let payload = record.encryptedValues["payload"] as? Data else { throw Failure.invalidObject }
        let version: UInt8 = legacy ? 0 : 2
        if payload.first == version { return .inline(Data(payload.dropFirst())) }
        guard payload == Data([version + 1]), let source = record["file"] as? CKAsset else {
            throw Failure.invalidObject
        }
        return .asset(try CloudAsset(source))
    }

    // Per-item failures are separate from transport errors. Keep successes,
    // and repeat only transient failures after the longest requested wait.
    func batch<T: Sendable>(_ names: [String],
                            run: ([String]) async throws -> CloudResults<T>) async throws -> CloudResults<T> {
        let ticket = revision
        var pending = names
        var results = CloudResults<T>()
        var attempt = 0
        while !pending.isEmpty {
            try Task.checkCancellation()
            guard ticket == revision else { throw Failure.changedAccount }
            let received = try await run(pending)
            try Task.checkCancellation()
            guard ticket == revision else { throw Failure.changedAccount }
            var retry = [String]()
            var delay = 0.0
            for id in pending {
                guard let item = received[id] else { throw Failure.invalidObject }
                if case let .failure(error as CKError) = item, error.encryptedDataWasReset { throw Failure.resetKeys }
                if case let .failure(error) = item, let wait = Self.delay(for: error, attempt: attempt) {
                    delay = max(delay, wait)
                    retry.append(id)
                } else {
                    results[id] = item
                }
            }
            if !retry.isEmpty { try await Task.sleep(for: .seconds(delay)) }
            pending = retry
            attempt += 1
        }
        return results
    }

    func save(_ objects: [String: CloudPayload]) async throws -> CloudResults<Void> {
        guard let first = objects.keys.first else { return [:] }
        let zone = try Zone(key: first)
        for id in objects.keys {
            guard try Zone(key: id) == zone else { throw Failure.invalidObject }
            if zone == .media, case .inline = objects[id] { throw Failure.invalidObject }
        }
        return try await batch(Array(objects.keys)) { ids in
            try await access(zone) { database, zoneID in
                let records = ids.map { Self.record(objects[$0]!, key: CKRecord.ID(recordName: $0, zoneID: zoneID)) }
                // Entries are per installation. Media IDs are immutable, so a
                // conflict requires comparing the encrypted original on readback.
                let policy: CKModifyRecordsOperation.RecordSavePolicy = zone == .media ? .ifServerRecordUnchanged : .allKeys
                let saved = try await database.modifyRecords(saving: records, deleting: [], savePolicy: policy,
                                                             atomically: false)
                var results = CloudResults<Void>()
                for (key, value) in saved.saveResults {
                    results[key.recordName] = value.map { _ in () }.mapError { error in
                        if (error as? CKError)?.code == .serverRecordChanged { return Failure.exists }
                        return error
                    }
                }
                return results
            }
        }
    }

    // A reused attachment may have outlived its last snapshot. Ask for the
    // small encrypted marker only, never the CKAsset or the original bytes.
    func missingMedia(_ ids: [String]) async throws -> Set<String> {
        for id in ids { guard try Zone(key: id) == .media else { throw Failure.invalidObject } }
        let results: CloudResults<Bool> = try await batch(ids) { names in
            try await access(.media) { database, zoneID in
                let keys = names.map { CKRecord.ID(recordName: $0, zoneID: zoneID) }
                let records = try await database.records(for: keys, desiredKeys: ["payload"])
                var found = CloudResults<Bool>()
                for (key, value) in records {
                    found[key.recordName] = Result {
                        do {
                            let record = try value.get()
                            guard record.encryptedValues["payload"] as? Data == Data([3]) else { throw Failure.invalidObject }
                            return true
                        } catch let error as CKError where error.code == .unknownItem && !error.encryptedDataWasReset {
                            return false
                        }
                    }
                }
                return found
            }
        }
        return try Set(results.compactMap { try $0.value.get() ? nil : $0.key })
    }

    func fetch(_ ids: [String], legacy: Bool = false) async throws -> CloudResults<CloudPayload> {
        guard let first = ids.first else { return [:] }
        let zone = try Zone(key: first, legacy: legacy)
        for id in ids where try Zone(key: id, legacy: legacy) != zone { throw Failure.invalidObject }
        return try await batch(ids) { names in
            try await access(zone) { database, zoneID in
                let keys = names.map { CKRecord.ID(recordName: $0, zoneID: zoneID) }
                let records = try await database.records(for: keys)
                var results = CloudResults<CloudPayload>()
                for (key, record) in records {
                    results[key.recordName] = Result {
                        do { return try Self.payload(record.get(), legacy: legacy) }
                        catch let error as CKError where error.code == .unknownItem { throw JournalFailure.unavailableMedia }
                    }
                }
                return results
            }
        }
    }

    func changes(since token: Data?, legacy: Bool = false) async throws -> CloudBatch {
        let start = token.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        if token != nil && start == nil { throw Failure.expiredToken }
        let zone: Zone = legacy ? .oldEntries : .entries
        do {
            return try await access(zone) { database, zoneID in
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: start, resultsLimit: 32)
                var records = [String: CloudPayload]()
                // Entry deletions are represented by authenticated tombstones.
                // A missing key marker or an out-of-band deletion is not a tombstone.
                guard page.deletions.isEmpty else { throw Failure.resetKeys }
                for (id, item) in page.modificationResultsByID {
                    let record = try item.get().record
                    if !legacy, id.recordName == CloudCipher.verifierID { continue }
                    guard try Zone(key: id.recordName, legacy: legacy) == zone else { throw Failure.invalidObject }
                    records[id.recordName] = try Self.payload(record, legacy: legacy)
                }
                let next = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                return CloudBatch(records: records, token: next, more: page.moreComing)
            }
        } catch let error as CKError where error.code == .zoneNotFound {
            if legacy && token == nil { return CloudBatch(records: [:], token: nil) }
            throw Failure.resetKeys
        }
    }
}
