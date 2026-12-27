import Foundation
import CryptoKit

enum FolderIntent: Sendable {
    case create, join, renew
}

enum FolderFailure: LocalizedError {
    case access, occupied, changedFolder, invalidObject, invalidSecret, exists, waiting, missingPage, localOriginal, unavailable
    case alreadyConnected, notInitialized, wrongSelection
    case sealConflict(Day), writingConflict(Day), reviewChanged

    var errorDescription: String? {
        switch self {
        case .access: "暂时无法访问同步文件夹。请检查文件服务，或重新选择原文件夹。"
        case .occupied: "这个文件夹已有其他内容。请选择专用的空文件夹。"
        case .alreadyConnected: "这里已有同步记录。请选择「加入已有同步」。"
        case .notInitialized: "这里还没有同步标记。请选首台设备用的文件夹，或等云盘更新后再试。"
        case .wrongSelection: "目录编号与原文件夹不符。要连接其他目录，请选「加入已有同步」。"
        case .changedFolder: "文件夹标识已变更，已暂停同步。请重新选择原文件夹。"
        case .invalidObject: "有文件未通过校验，相关内容暂缓同步。本机原文仍保留。"
        case .invalidSecret: "同步恢复密钥与此文件夹不符，请核对后重试。"
        case .exists: "文件夹已由另一台设备设置，请重新选择。"
        case .localOriginal: "有本机附件缺失或损坏，相关日记暂缓上传。可在「本机储存空间」检查完整性。"
        case .sealConflict(let day): "\(day) 的封存记录有冲突。已保留本机和文件夹中的版本，暂缓合并这一天。"
        case .writingConflict(let day): "\(day) 有不同的改稿，已保留各自的版本。暂缓合并这一天，其他日期照常同步。"
        case .reviewChanged: "核对期间内容有了变化。请重新同步后再核对。"
        case .missingPage: "同步文件夹缺少记录。可等待文件到齐，或重新选择原文件夹，用本机内容补回。"
        case .waiting: "文件还没到齐。待文件服务更新后会再同步。"
        case .unavailable: "暂时无法完成同步，待传内容仍保留在本机。"
        }
    }
}

typealias SyncResults<Value> = [String: Result<Value, Error>]

struct SyncInventory: Sendable {
    let pages: Set<String>
    let originals: Set<String>
    var hasInvalidPage = false

    // Destructive maintenance needs the whole inventory, even when a
    // provider has renamed a conflicting copy.
    var completePages: Set<String> {
        get throws {
            guard !hasInvalidPage else { throw FolderFailure.invalidObject }
            return pages
        }
    }
}

/// Each immutable page is the unit of publication and restart. Media is addressed separately.
protocol SyncRepository: Actor {
    func verify(_ cipher: SyncCipher) async throws
    func inventory() async throws -> SyncInventory
    func readPage(_ id: String) async throws -> [String: Data]
    func readPages(_ ids: [String]) async throws -> SyncResults<[String: Data]>
    func writePage(_ records: [String: Data]) async throws -> String
    func saveMedia(_ files: [String: SyncAsset]) async throws -> SyncResults<Void>
    func fetchMedia(_ ids: [String: UInt64]) async throws -> SyncResults<SyncAsset>
}

extension SyncRepository {
    func readPages(_ ids: [String]) async throws -> SyncResults<[String: Data]> {
        guard let id = ids.first else { return [:] }
        do { return [id: .success(try await readPage(id))] }
        catch { return [id: .failure(error)] }
    }
}

struct FolderSelection: Sendable {
    let link: FolderLink
    let folderID: String
    let verifier: Data?
}

/// Only opaque, encrypted snapshots and encrypted originals cross the folder boundary.
/// No shared database, mutable global manifest, timestamps, or per-device paths.
actor FolderVault: SyncRepository {
    private let queue = DispatchSerialQueue(label: "Diary.folder.access", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private struct Marker: Codable {
        let version: Int
        let id: String
        let verifier: Data
    }

    static let marker = "Cijian.sync"
    private static let pageLimit = 64 << 20
    let access: FolderAccess
    let markerData: Data
    private let identity: Marker
    nonisolated let link: FolderLink

    private init(_ access: FolderAccess, marker: (Data, Marker)) {
        self.access = access
        link = access.link
        markerData = marker.0
        identity = marker.1
    }

    @FolderOperations static func inspect(_ url: URL, for intent: FolderIntent) async throws -> FolderSelection {
        let access = try FolderAccess(url)
        let names = try await access.names()
        // A provider may still be delivering the marker. Joining must never
        // initialize a second folder, even when the directory looks empty.
        if intent == .create {
            guard !names.contains(marker) else { throw FolderFailure.alreadyConnected }
            guard names.isEmpty else { throw FolderFailure.occupied }
            return FolderSelection(link: access.link, folderID: UUID().uuidString, verifier: nil)
        }
        guard names.contains(marker) else { throw FolderFailure.notInitialized }
        let (_, identity) = try await readMarker(access)
        return FolderSelection(link: access.link, folderID: identity.id, verifier: identity.verifier)
    }

    @FolderOperations static func connect(_ choice: FolderSelection, cipher: SyncCipher) async throws -> FolderLink {
        guard choice.folderID == cipher.folderID else { throw FolderFailure.changedFolder }
        let access = try FolderAccess(resolving: choice.link)
        if choice.verifier == nil {
            let header = Marker(version: 1, id: choice.folderID, verifier: try cipher.verifier())
            let data = try JSONEncoder().encode(header)
            do {
                try await access.publish(marker, marker: marker, expected: nil) { url in
                    try data.write(to: url, options: .withoutOverwriting)
                }
            } catch FolderFailure.occupied {
                // Our previous attempt may have published the marker just before
                // suspension. Never replace it or accept a different folder.
                guard let (_, current) = try? await readMarker(access), current.id == choice.folderID
                else { throw FolderFailure.occupied }
                try cipher.confirm(current.verifier)
                return access.link
            }
        }
        let (_, current) = try await readMarker(access)
        guard current.id == choice.folderID, choice.verifier == nil || choice.verifier == current.verifier else {
            throw FolderFailure.changedFolder
        }
        try cipher.confirm(current.verifier)
        return access.link
    }

    @FolderOperations static func open(_ link: FolderLink, observer: FolderAccess.Observer? = nil) async throws -> FolderVault {
        let access = try FolderAccess(resolving: link, observer: observer)
        return try await FolderVault(access, marker: readMarker(access))
    }

    private nonisolated(nonsending) static func readMarker(_ access: FolderAccess) async throws -> (Data, Marker) {
        do {
            let data = try await access.read(marker, limit: 4096) { try Data(contentsOf: $0) }
            guard let item = try? JSONDecoder().decode(Marker.self, from: data),
                  item.version == 1, UUID(uuidString: item.id)?.uuidString == item.id, !item.verifier.isEmpty
            else { throw FolderFailure.invalidObject }
            return (data, item)
        } catch CocoaError.fileReadNoSuchFile { throw FolderFailure.changedFolder }
    }

    func verify(_ cipher: SyncCipher) async throws {
        guard identity.id == cipher.folderID, try await Self.readMarker(access).0 == markerData else {
            throw FolderFailure.changedFolder
        }
        try cipher.confirm(identity.verifier)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hex(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validate(_ entries: [String: Data]) throws {
        guard (1...32).contains(entries.count), entries.keys.allSatisfy({
            $0.hasPrefix("entry-") && hex(String($0.dropFirst(6)))
        }) else { throw FolderFailure.invalidObject }
    }

    func inventory() async throws -> SyncInventory {
        try await inventory(access.names())
    }

    nonisolated func inventory(_ names: Set<String>) throws -> SyncInventory {
        guard names.contains(Self.marker) else { throw FolderFailure.changedFolder }
        var pages = Set<String>()
        var originals = Set<String>()
        var invalid = false
        for name in names {
            if name.hasPrefix("media-"), name.hasSuffix(".cij") {
                originals.insert(String(name.dropLast(4)))
            }
            guard name.hasPrefix("page-") else { continue }
            let id = String(name.dropFirst(5).dropLast(4))
            guard name.hasSuffix(".cij"), Self.hex(id) else { invalid = true; continue }
            pages.insert(id)
        }
        return SyncInventory(pages: pages, originals: originals, hasInvalidPage: invalid)
    }

    func readPage(_ id: String, inspecting: (URL) throws -> Void) async throws -> [String: Data] {
        guard Self.hex(id) else { throw FolderFailure.invalidObject }
        return try await access.read("page-\(id).cij", limit: UInt64(Self.pageLimit)) { url in
            try inspecting(url)
            let data = try Data(contentsOf: url)
            guard Self.digest(data) == id else { throw FolderFailure.invalidObject }
            let entries = try PropertyListDecoder().decode([String: Data].self, from: data)
            try Self.validate(entries)
            return entries
        }
    }

    func readPage(_ id: String) async throws -> [String: Data] {
        try await readPage(id, inspecting: { _ in })
    }

    func readPages(_ ids: [String]) async throws -> SyncResults<[String: Data]> {
        guard ids.count <= 8, ids.allSatisfy(Self.hex) else { throw FolderFailure.invalidObject }
        // A batch bounds memory and database work. Each file gets one
        // coordination, released before requesting the next one.
        var result = SyncResults<[String: Data]>()
        var bytes = 0, entries = 0
        for id in ids {
            try Task.checkCancellation()
            do {
                let records = try await readPage(id)
                result[id] = .success(records)
                bytes += records.values.reduce(0) { $0 + $1.count }
                entries += records.count
                if bytes >= 2 << 20 || entries >= 32 { break }
            } catch {
                result[id] = .failure(error)
                break
            }
        }
        return result
    }

    func writePage(_ records: [String: Data]) async throws -> String {
        try Self.validate(records)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(records)
        guard data.count <= Self.pageLimit else { throw FolderFailure.invalidObject }
        let id = Self.digest(data)
        do {
            try await access.publish("page-\(id).cij", marker: Self.marker, expected: markerData) { url in
                try data.write(to: url, options: .withoutOverwriting)
            }
        } catch FolderFailure.exists {
            guard try await readPage(id) == records else { throw FolderFailure.invalidObject }
        }
        return id
    }

    private static func mediaName(_ id: String) throws -> String {
        let value = String(id.dropFirst(6))
        guard id.hasPrefix("media-"), UUID(uuidString: value)?.uuidString == value else {
            throw FolderFailure.invalidObject
        }
        return id + ".cij"
    }

    func saveMedia(_ files: [String: SyncAsset]) async throws -> SyncResults<Void> {
        var results = SyncResults<Void>()
        for (id, asset) in files {
            try Task.checkCancellation()
            let name = try Self.mediaName(id)
            do {
                try await access.publish(name, marker: Self.marker, expected: markerData) { temp in
                    try FileManager.default.copyItem(at: asset.url, to: temp)
                }
                results[id] = .success(())
            } catch { results[id] = .failure(error) }
        }
        return results
    }

    func fetchMedia(_ ids: [String: UInt64]) async throws -> SyncResults<SyncAsset> {
        var results = SyncResults<SyncAsset>()
        for (id, bytes) in ids {
            try Task.checkCancellation()
            let name = try Self.mediaName(id)
            do {
                let asset = try await access.read(name, limit: bytes, acceptingVerifiedMedia: true) { url in
                    guard try FileFrames.regularSize(url) == bytes else { throw FolderFailure.invalidObject }
                    return try SyncAsset(copying: url)
                }
                results[id] = .success(asset)
            } catch CocoaError.fileReadNoSuchFile { results[id] = .failure(FolderFailure.waiting) }
            catch { results[id] = .failure(error) }
        }
        return results
    }
}
