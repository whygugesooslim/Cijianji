import SwiftUI
import ImageIO
import Synchronization

private struct BitmapKey: Hashable, Sendable {
    let id: UUID
    let pixels: Int
    let vault: URL
    let access: UUID

    init?(_ file: MediaFile, in vault: MediaVault, pixels: Int) {
        guard let access = vault.session.openID else { return nil }
        self.access = access
        id = file.id
        self.pixels = max(1, pixels)
        self.vault = vault.directory
    }
}

// References to just the incoming screen, independent of the prefetch LRU.
// A thumbnail takes ownership on appearance. There is no second pixel copy.
@MainActor final class FirstScreenImages {
    private var images = [BitmapKey: CGImage]()

    static func prepare(_ targets: [DiaryComposer.MediaTarget], in vault: MediaVault,
                        priority: Int, pin: Bool = true) async throws -> FirstScreenImages? {
        try Task.checkCancellation()
        guard let access = vault.session.openID else { throw CancellationError() }
        if priority == 3 && pin { DiaryImages.trim(keeping: Set(targets.map(\.file.id))) }
        guard !targets.isEmpty else { return nil }
        let prepared = priority == 3 ? FirstScreenImages() : nil
        try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, item) in targets.enumerated() {
                if let image = DiaryImages.cached(item.file, in: vault, pixels: item.pixels) {
                    prepared?.add(image, for: item.file, in: vault, pixels: item.pixels)
                    continue
                }
                group.addTask {
                    (index, try await DiaryImages.load(item.file, in: vault, pixels: item.pixels, priority: priority))
                }
            }
            for try await (index, image) in group {
                let item = targets[index]
                prepared?.add(image, for: item.file, in: vault, pixels: item.pixels)
            }
        }
        try Task.checkCancellation()
        guard vault.session.openID == access else { throw CancellationError() }
        return prepared
    }

    private func add(_ image: CGImage, for file: MediaFile, in vault: MediaVault, pixels: Int) {
        guard let key = BitmapKey(file, in: vault, pixels: pixels) else { return }
        images[key] = image
    }

    func image(_ file: MediaFile, in vault: MediaVault, pixels: Int, take: Bool = false) -> CGImage? {
        guard let key = BitmapKey(file, in: vault, pixels: pixels) else { clear(); return nil }
        return take ? images.removeValue(forKey: key) : images[key]
    }

    func clear() { images.removeAll() }
}

extension EnvironmentValues {
    @Entry var firstScreenImages: FirstScreenImages?
    @Entry var diaryResourcesLimited = false
}

private final class SharedDecode: @unchecked Sendable {
    let id: UUID
    let task: Task<CGImage, Error>
    private let count = Mutex(1)
    // Only read or raised while BitmapCache holds its state lock.
    private(set) var priority: Int
    init(id: UUID, priority: Int, _ task: Task<CGImage, Error>) {
        self.id = id
        self.priority = priority
        self.task = task
    }
    func retain(priority: Int) -> Bool {
        count.withLock { users in
            guard users > 0 else { return false }
            users += 1
            self.priority = max(self.priority, priority)
            return true
        }
    }
    func release() {
        let shouldCancel = count.withLock { c -> Bool in
            c -= 1
            return c <= 0
        }
        if shouldCancel { task.cancel() }
    }
}

private final class BitmapCache: @unchecked Sendable {
    struct Entry {
        let image: CGImage
        let cost: Int
        var lastUsed: UInt64
        var pinned: Bool
    }

    struct Waiter {
        let id: UUID
        let priority: Int
        let key: BitmapKey?
        let detail: Bool
        let continuation: CheckedContinuation<Bool, Never>
    }

    struct State {
        var epoch: UInt64 = 0
        var tick: UInt64 = 0
        var constrained = false
        var entries: [BitmapKey: Entry] = [:]
        var visible: Set<UUID> = []
        var totalBytes = 0
        var active = 0
        var detailActive = false
        var waiters: [Waiter] = []
        var inFlight: [BitmapKey: SharedDecode] = [:]
        var durations: [TimeInterval] = []

        var budget: Int { constrained ? 12 << 20 : 32 << 20 }
        var concurrency: Int { constrained ? 1 : 2 }

        // A cancelled Core Graphics draw may still hold the source bitmap.
        // Allow a normal thumbnail alongside it, never another large detail.
        func available(detail: Bool) -> Bool {
            active < concurrency && !(detail && detailActive)
        }

        mutating func reserve(detail: Bool) {
            active += 1
            if detail { detailActive = true }
        }

        mutating func evict(to limit: Int) {
            if totalBytes <= limit { return }
            let unpinned = entries.filter { !$0.value.pinned }
                .sorted { $0.value.lastUsed < $1.value.lastUsed }
            for (key, _) in unpinned {
                if totalBytes <= limit { return }
                if let removed = entries.removeValue(forKey: key) {
                    totalBytes -= removed.cost
                }
            }
            if totalBytes <= limit { return }
            let pinned = entries.sorted { $0.value.lastUsed < $1.value.lastUsed }
            for (key, _) in pinned {
                if totalBytes <= limit { return }
                if let removed = entries.removeValue(forKey: key) {
                    totalBytes -= removed.cost
                }
            }
        }
    }

    private let state = Mutex(State())
    // Tokens are set exactly once in init. All shared mutable state is inside the mutex.
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                            object: nil, queue: nil) { [weak self] _ in
            self?.setConstrained(true)
        })
        // DiaryApp combines power, thermal and memory pressure. A later
        // power notification must not lift a still-active memory warning.
        observers.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                            object: nil, queue: nil) { [weak self] _ in
            self?.purgeAll()
        })
        setConstrained(DiaryImages.powerLimited)
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
    }

    var currentEpoch: UInt64 { state.withLock { $0.epoch } }

    var cachedBytes: Int { state.withLock { $0.totalBytes } }
    var constrained: Bool { state.withLock { $0.constrained } }

    var averageDecodeTime: TimeInterval {
        state.withLock { st in
            guard !st.durations.isEmpty else { return 0.035 }
            return st.durations.reduce(0, +) / Double(st.durations.count)
        }
    }

    func setConstrained(_ constrained: Bool) {
        let waiters: [Waiter] = state.withLock { st in
            st.constrained = constrained
            st.evict(to: st.budget)
            return Self.popReadyWaiters(&st)
        }
        for w in waiters { w.continuation.resume(returning: true) }
    }

    func cached(_ key: BitmapKey) -> CGImage? {
        state.withLock { st in
            guard var entry = st.entries[key] else { return nil }
            st.tick &+= 1
            entry.lastUsed = st.tick
            st.entries[key] = entry
            return entry.image
        }
    }

    func trim(keeping ids: Set<UUID>, aggressive: Bool) {
        state.withLock { st in
            st.visible = ids
            if aggressive && ids.isEmpty {
                st.entries.removeAll()
                st.totalBytes = 0
                return
            }
            for key in Array(st.entries.keys) {
                if aggressive && !ids.contains(key.id) {
                    if let removed = st.entries.removeValue(forKey: key) {
                        st.totalBytes -= removed.cost
                    }
                } else if var entry = st.entries[key] {
                    entry.pinned = ids.contains(key.id)
                    st.entries[key] = entry
                }
            }
            st.evict(to: st.budget)
        }
    }

    func purgeAll() {
        let (tasks, waiters) = state.withLock { st -> ([SharedDecode], [Waiter]) in
            st.epoch &+= 1
            st.visible.removeAll()
            st.entries.removeAll()
            st.totalBytes = 0
            let tasks = Array(st.inFlight.values)
            st.inFlight.removeAll()
            let waiters = st.waiters
            st.waiters.removeAll()
            return (tasks, waiters)
        }
        for t in tasks { t.task.cancel() }
        for w in waiters { w.continuation.resume(returning: false) }
    }

    func acquireShared(_ key: BitmapKey, id: UUID, priority: Int, create: () -> Task<CGImage, Error>) -> SharedDecode {
        state.withLock { st in
            if let existing = st.inFlight[key], !existing.task.isCancelled, existing.retain(priority: priority) {
                return existing
            }
            let shared = SharedDecode(id: id, priority: priority, create())
            st.inFlight[key] = shared
            return shared
        }
    }

    func finishShared(_ key: BitmapKey, id: UUID) {
        state.withLock { st in
            if st.inFlight[key]?.id == id {
                st.inFlight[key] = nil
            }
        }
    }

    // Only a continuation resumed with true owns a slot. Cancelling a queued
    // request must never release a different decoder's reservation.
    func acquireSlot(priority: Int, key: BitmapKey? = nil, detail: Bool) async throws {
        try Task.checkCancellation()
        let id = UUID()
        let acquired: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let grant = state.withLock { st -> Bool? in
                    guard !Task.isCancelled else { return false }
                    if st.available(detail: detail) {
                        st.reserve(detail: detail)
                        return true
                    }
                    st.waiters.append(Waiter(id: id, priority: priority, key: key, detail: detail, continuation: continuation))
                    return nil
                }
                if let grant { continuation.resume(returning: grant) }
            }
        } onCancel: {
            let cancelled = state.withLock { st -> Waiter? in
                guard let index = st.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return st.waiters.remove(at: index)
            }
            cancelled?.continuation.resume(returning: false)
        }
        guard acquired else { throw CancellationError() }
        if Task.isCancelled {
            releaseSlot(detail: detail)
            throw CancellationError()
        }
    }

    func releaseSlot(detail: Bool) {
        let ready = state.withLock { st -> [Waiter] in
            st.active -= 1
            if detail { st.detailActive = false }
            return Self.popReadyWaiters(&st)
        }
        for w in ready { w.continuation.resume(returning: true) }
    }

    private static func popReadyWaiters(_ st: inout State) -> [Waiter] {
        var ready: [Waiter] = []
        // A neighbor already waiting for a slot can become the visible page.
        // Re-evaluate at dispatch so it moves ahead without a second decode.
        func priority(_ waiter: Waiter) -> Int {
            guard let key = waiter.key, let shared = st.inFlight[key] else { return waiter.priority }
            return max(waiter.priority, shared.priority)
        }
        while st.active < st.concurrency, !st.waiters.isEmpty {
            var best: Int?
            for i in st.waiters.indices where st.available(detail: st.waiters[i].detail) {
                if let best, priority(st.waiters[i]) <= priority(st.waiters[best]) { continue }
                best = i
            }
            guard let best else { break }
            let next = st.waiters.remove(at: best)
            st.reserve(detail: next.detail)
            ready.append(next)
        }
        return ready
    }

    func store(_ image: CGImage, for key: BitmapKey, startEpoch: UInt64, duration: TimeInterval) {
        let cost = image.bytesPerRow * image.height
        state.withLock { st in
            st.durations.append(duration)
            if st.durations.count > 8 { st.durations.removeFirst() }
            guard startEpoch == st.epoch, cost <= st.budget else { return }
            st.tick &+= 1
            if let prior = st.entries.removeValue(forKey: key) {
                st.totalBytes -= prior.cost
            }
            st.entries[key] = Entry(image: image, cost: cost, lastUsed: st.tick, pinned: st.visible.contains(key.id))
            st.totalBytes += cost
            st.evict(to: st.budget)
        }
    }
}

enum DiaryImages {
    private static let cache = BitmapCache()
    #if DEBUG
    @TaskLocal static var beforeDecode: (@Sendable (MediaFile) async throws -> Void)?
    #endif

    static func cached(_ file: MediaFile, in vault: MediaVault, pixels: Int) -> CGImage? {
        guard let key = BitmapKey(file, in: vault, pixels: pixels) else { return nil }
        return cache.cached(key)
    }

    static var powerLimited: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    static var cachedBytes: Int { cache.cachedBytes }
    static var constrained: Bool { cache.constrained }

    static var averageDecodeTime: TimeInterval { cache.averageDecodeTime }

    static func setConstrained(_ constrained: Bool) { cache.setConstrained(constrained) }

    static func trim(keeping ids: Set<UUID> = [], aggressive: Bool = false) {
        cache.trim(keeping: ids, aggressive: aggressive)
    }

    static func purgeAll() { cache.purgeAll() }

    static func targetPixels(for size: CGSize, file: MediaFile, scale: CGFloat) -> Int {
        let wanted = max(1, Int(ceil(max(size.width, size.height) * max(1, scale))))
        let ceiling = (file.width > 0 && file.height > 0) ? min(2400, max(file.width, file.height)) : 2400
        return max(1, min(ceiling, wanted))
    }

    /// The reader has insets and may be above the keyboard. The viewer fits the full window.
    static func previewPixels(for window: CGSize, file: MediaFile, scale: CGFloat) -> Int {
        let pixels: CGFloat
        if file.width > 0, file.height > 0 {
            let width = CGFloat(file.width), height = CGFloat(file.height)
            let fit = min(window.width / width, window.height / height)
            pixels = max(width, height) * min(1, fit * max(scale, 1))
        } else {
            pixels = max(window.width, window.height) * max(scale, 1)
        }
        return max(1, min(4096, Int(ceil(pixels))))
    }

    static func load(_ file: MediaFile, in vault: MediaVault, pixels: Int,
                     priority: Int = 2, cacheResult: Bool = true) async throws -> CGImage {
        try Task.checkCancellation()
        guard let key = BitmapKey(file, in: vault, pixels: pixels) else { throw CancellationError() }
        if cacheResult, let hit = cache.cached(key) { return hit }
        #if DEBUG
        try await beforeDecode?(file)
        #if targetEnvironment(simulator)
        if priority == 3 && ProcessInfo.processInfo.arguments.contains("-DiarySlowMedia") {
            try await Task.sleep(for: .milliseconds(300))
        }
        #endif
        #endif
        try Task.checkCancellation()
        guard key.access == vault.session.openID else { throw CancellationError() }
        if !cacheResult {
            return try await decode(file, in: vault, key: key, priority: priority, cacheResult: false)
        }
        let decodeID = UUID()
        let shared = cache.acquireShared(key, id: decodeID, priority: priority) {
            Task.detached(priority: priority >= 3 ? .userInitiated : .utility) {
                defer { cache.finishShared(key, id: decodeID) }
                return try await decode(file, in: vault, key: key, priority: priority, cacheResult: true)
            }
        }
        return try await withTaskCancellationHandler {
            let result = try await shared.task.value
            try Task.checkCancellation()
            guard key.access == vault.session.openID else { throw CancellationError() }
            return result
        } onCancel: {
            shared.release()
        }
    }

    @concurrent private static func decode(_ file: MediaFile, in vault: MediaVault, key: BitmapKey,
                                           priority: Int, cacheResult: Bool) async throws -> CGImage {
        let startEpoch = cache.currentEpoch
        let pixels = key.pixels
        let detail = pixels > 2400
        try await cache.acquireSlot(priority: priority, key: cacheResult ? key : nil, detail: detail)
        defer { cache.releaseSlot(detail: detail) }
        try Task.checkCancellation()
        guard key.access == vault.session.openID, startEpoch == cache.currentEpoch else { throw CancellationError() }
        // A prediction can finish between the first lookup and queueing this
        // request. Reuse its exact bitmap even if the shared task has retired.
        if cacheResult, let hit = cache.cached(key) { return hit }
        let started = ContinuousClock.now
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let image: CGImage = try vault.withImageSource(file) { source in
            try Task.checkCancellation()
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Task.checkCancellation()
            return decoded
        }
        try Task.checkCancellation()
        guard key.access == vault.session.openID, startEpoch == cache.currentEpoch else { throw CancellationError() }
        let elapsed = started.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        if cacheResult {
            cache.store(image, for: key, startEpoch: startEpoch, duration: seconds)
        }
        return image
    }

    @concurrent static func sourceSize(_ file: MediaFile, in vault: MediaVault) async throws -> CGSize {
        try Task.checkCancellation()
        return try vault.withImageSource(file) { source in
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let rotated = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
            return CGSize(width: rotated ? h : w, height: rotated ? w : h)
        }
    }

    // A floating-point extended space cannot back our 8-bit tile. Keep
    // the source primaries and transfer curve (including linear P3) while
    // converting only the requested pixels into a standard-range surface.
    static func regionContext(width: Int, height: Int, source: CGColorSpace?) -> CGContext? {
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        if let source, source.model == .rgb {
            let output = CGColorSpaceUsesExtendedRange(source) ? CGColorSpaceCreateCopyWithStandardRange(source) : source
            if let tile = context(output) { return tile }
        }
        return CGColorSpace(name: CGColorSpace.sRGB).flatMap(context)
    }

    @concurrent static func loadRegion(_ file: MediaFile, in vault: MediaVault,
                           normalizedRect: CGRect, maxPixels: Int,
                           reader: ImageRegionReader = ImageRegionReader()) async throws -> CGImage {
        let clamped = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let startEpoch = cache.currentEpoch
        try await cache.acquireSlot(priority: 3, detail: true)
        defer { cache.releaseSlot(detail: true) }
        #if DEBUG
        try await beforeDecode?(file)
        #endif
        try Task.checkCancellation()
        guard startEpoch == cache.currentEpoch else { throw CancellationError() }
        let result = try await reader.read(file, in: vault, chunks: constrained ? 1 : 2) { source in
            try Task.checkCancellation()
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let full = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { throw CocoaError(.fileReadCorruptFile) }
            let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            let rawW = CGFloat(full.width), rawH = CGFloat(full.height)
            let corners = [
                CGPoint(x: clamped.minX, y: clamped.minY), CGPoint(x: clamped.maxX, y: clamped.minY),
                CGPoint(x: clamped.minX, y: clamped.maxY), CGPoint(x: clamped.maxX, y: clamped.maxY)
            ].map { rawPoint($0, orientation: orientation) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            let bounds = CGRect(x: 0, y: 0, width: rawW, height: rawH)
            let rawRect = CGRect(
                x: (xs.min() ?? 0) * rawW, y: (ys.min() ?? 0) * rawH,
                width: ((xs.max() ?? 1) - (xs.min() ?? 0)) * rawW,
                height: ((ys.max() ?? 1) - (ys.min() ?? 0)) * rawH
            ).intersection(bounds)
            guard !rawRect.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            // Decode enclosing pixels, then draw the exact fractional viewport.
            // Rounding position and size separately loses the far edge on a pan.
            let crop = rawRect.integral.intersection(bounds)
            let rendered: CGImage? = try autoreleasepool {
                try Task.checkCancellation()
                guard let slice = full.cropping(to: crop) else { return nil }
                let orientedW = orientation >= 5 ? rawRect.height : rawRect.width
                let orientedH = orientation >= 5 ? rawRect.width : rawRect.height
                let scale = min(1, CGFloat(max(1, maxPixels)) / max(orientedW, orientedH))
                let outW = max(1, Int((orientedW * scale).rounded()))
                let outH = max(1, Int((orientedH * scale).rounded()))
                guard let ctx = regionContext(width: outW, height: outH, source: slice.colorSpace) else { return nil }
                ctx.interpolationQuality = .high
                applyOrientationTransform(orientation, width: CGFloat(outW), height: CGFloat(outH), in: ctx)
                let sx = CGFloat(orientation >= 5 ? outH : outW) / rawRect.width
                let sy = CGFloat(orientation >= 5 ? outW : outH) / rawRect.height
                try Task.checkCancellation()
                ctx.draw(slice, in: CGRect(x: (crop.minX - rawRect.minX) * sx,
                                           y: (rawRect.maxY - crop.maxY) * sy,
                                           width: crop.width * sx, height: crop.height * sy))
                return ctx.makeImage()
            }
            guard let rendered else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            return rendered
        }
        guard !vault.session.locked, startEpoch == cache.currentEpoch else { throw CancellationError() }
        return result
    }

    private static func rawPoint(_ p: CGPoint, orientation: Int) -> CGPoint {
        switch orientation {
        case 2: CGPoint(x: 1 - p.x, y: p.y)
        case 3: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 4: CGPoint(x: p.x, y: 1 - p.y)
        case 5: CGPoint(x: p.y, y: p.x)
        case 6: CGPoint(x: p.y, y: 1 - p.x)
        case 7: CGPoint(x: 1 - p.y, y: 1 - p.x)
        case 8: CGPoint(x: 1 - p.y, y: p.x)
        default: p
        }
    }

    private static func applyOrientationTransform(_ orientation: Int, width w: CGFloat, height h: CGFloat, in ctx: CGContext) {
        switch orientation {
        case 2: ctx.translateBy(x: w, y: 0); ctx.scaleBy(x: -1, y: 1)
        case 3: ctx.translateBy(x: w, y: h); ctx.rotate(by: .pi)
        case 4: ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)
        case 5: ctx.translateBy(x: w, y: h); ctx.rotate(by: .pi / 2); ctx.scaleBy(x: -1, y: 1)
        case 6: ctx.translateBy(x: 0, y: h); ctx.rotate(by: -.pi / 2)
        case 7: ctx.scaleBy(x: -1, y: 1); ctx.rotate(by: .pi / 2)
        case 8: ctx.translateBy(x: w, y: 0); ctx.rotate(by: .pi / 2)
        default: break
        }
    }

    static func ratio(_ file: MediaFile) -> CGFloat {
        guard file.width > 0 && file.height > 0 else { return 1 }
        return CGFloat(file.width) / CGFloat(file.height)
    }

    struct Row {
        let photos: [MediaFile]
        let height: CGFloat
    }

    static let gap: CGFloat = 5

    /// Keep the original order and fit every row to the same two edges.
    static func rows(_ files: [MediaFile], width: CGFloat) -> [Row] {
        let maxHeight = width * 1.55
        let narrow: CGFloat = 1 / 1.55
        var rows: [[MediaFile]] = [], current: [MediaFile] = []
        var sum: CGFloat = 0
        for file in files {
            let aspect = ratio(file)
            if current.count == 3 || (sum >= narrow && (sum + aspect > 3.4 || aspect > 2 || sum > 2)) {
                rows.append(current)
                current = []
                sum = 0
            }
            current.append(file)
            sum += aspect
        }
        guard !current.isEmpty else { return [] }
        // Avoid stranding a tall phone photo by itself after a landscape row.
        if sum < narrow, current.count < 3, var previous = rows.popLast() {
            current.insert(previous.removeLast(), at: 0)
            if !previous.isEmpty { rows.append(previous) }
        }
        rows.append(current)
        // Extremely tall sets may need a narrower rectangle. Limit the whole set
        // together rather than pinching just one row.
        let aspects = rows.map { $0.reduce(CGFloat.zero) { $0 + ratio($1) } }
        let gaps = rows.map { CGFloat($0.count - 1) * gap }
        let fitted = rows.indices.reduce(width) { min($0, maxHeight * aspects[$1] + gaps[$1]) }
        return rows.indices.map { i in
            Row(photos: rows[i], height: max(0, fitted - gaps[i]) / aspects[i])
        }
    }
}

struct DiaryThumbnail: View {
    let file: MediaFile
    let vault: MediaVault
    let size: CGSize
    let drawing: Bool
    let preview: Bool
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @Environment(\.firstScreenImages) private var firstScreen
    @State private var loaded: (key: BitmapKey, image: CGImage)?
    @State private var failed = false
    @State private var registration = UUID()
    private enum Visibility { case visible, nearby, offscreen }
    @State private var visibility: Visibility?

    var body: some View {
        let pixels = DiaryImages.targetPixels(for: size, file: file, scale: scale)
        let key = BitmapKey(file, in: vault, pixels: pixels)
        let available = phase != .background && lock?.covered != true && key != nil
        let nearby = preview || visibility != .offscreen
        let needed = !preview && nearby && visibility != nil && available
        // Visibility notifications arrive after layout. A warm image must
        // already be present when SwiftUI commits its first visible frame.
        let ready = available && nearby ? firstScreen?.image(file, in: vault, pixels: pixels) : nil
        let held = nearby && loaded?.key == key ? loaded?.image : nil
        let activeImage = ready ?? held ?? (available && nearby ? DiaryImages.cached(file, in: vault, pixels: pixels) : nil)
        let radius = min(17, min(size.width, size.height) * 0.12)
        let outline = RoundedRectangle(cornerRadius: drawing ? 0 : radius, style: .continuous)
        Group {
            if let activeImage {
                Image(decorative: activeImage, scale: scale)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .colorMultiply(drawing ? WritingInk.strokes : .white)
                    .clipShape(outline)
            } else if failed {
                Label("图片不可用", systemImage: "photo.badge.exclamationmark")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Color.clear
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(.contextMenuPreview, outline)
        .onChange(of: firstScreen.map(ObjectIdentifier.init), initial: true) { _, _ in
            if nearby && available, let key, let image = firstScreen?.image(file, in: vault, pixels: pixels, take: true) {
                loaded = (key, image)
                failed = false
            }
        }
        .onGeometryChange(for: Visibility.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return .offscreen }
            let image = CGRect(origin: .zero, size: proxy.size)
            if viewport.intersects(image) { return .visible }
            return viewport.insetBy(dx: 0, dy: -viewport.height * 0.35).intersects(image) ? .nearby : .offscreen
        } action: { visibility = $0 }
        .onChange(of: !preview && visibility == .visible ? pixels : 0, initial: true) { _, target in
            if target > 0 {
                lock?.trackMedia(registration, clear: { loaded = nil }) {
                    await show(pixels: target)
                }
            } else {
                lock?.forgetMedia(registration)
            }
        }
        .onChange(of: nearby) { _, value in if !value { loaded = nil } }
        .onChange(of: lock?.status) { _, status in if status == .locked { loaded = nil } }
        .task(id: needed ? key : nil) {
            if needed && loaded?.key != key { await show(pixels: pixels) }
        }
        .onDisappear {
            lock?.forgetMedia(registration)
            loaded = nil
        }
    }

    private func show(pixels: Int) async {
        guard let key = BitmapKey(file, in: vault, pixels: pixels) else { return }
        do {
            let thumbnail = try await DiaryImages.load(file, in: vault, pixels: pixels, priority: 3)
            try Task.checkCancellation()
            guard key.access == vault.session.openID else { return }
            loaded = (key, thumbnail)
            failed = false
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled && key.access == vault.session.openID { failed = true }
        }
    }
}

// One owner for both bitmaps, including while the full-screen cover is
// mounted. No immutable copy of the opening image survives a lock.
@MainActor @Observable
final class PhotoPresentation: Identifiable {
    let file: MediaFile
    let drawing: Bool
    let id: UUID
    private let basePixels: Int
    private(set) var image: CGImage?
    private(set) var tile: (image: CGImage, rect: CGRect)?
    private(set) var failed = false
    @ObservationIgnored private var regionReader: ImageRegionReader?
    private var lastScale: CGFloat = 1
    private var lastRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(file: MediaFile, drawing: Bool, image: CGImage) {
        self.file = file
        self.drawing = drawing
        self.id = file.id
        self.image = image
        basePixels = max(image.width, image.height)
    }

    func releaseSource() { regionReader = nil }

    func clear() {
        releaseSource()
        image = nil
        tile = nil
    }

    func restore(in vault: MediaVault, size: CGSize, scale: CGFloat) async {
        guard image == nil else { return }
        do {
            let base = try await DiaryImages.load(file, in: vault, pixels: basePixels,
                                                  priority: 3, cacheResult: false)
            try Task.checkCancellation()
            guard !vault.session.locked else { return }
            image = base
            try await prepare(in: vault, size: size, scale: scale, zoom: lastScale, rect: lastRect)
        } catch {
            if !Task.isCancelled && !vault.session.locked { failed = true }
        }
    }

    func prepare(in vault: MediaVault, size: CGSize, scale: CGFloat,
                 zoom: CGFloat, rect: CGRect, visible: CGRect? = nil) async throws {
        try Task.checkCancellation()
        guard let image, let access = vault.session.openID else { throw CancellationError() }
        lastScale = zoom
        lastRect = rect
        guard zoom > 1.01 else { releaseSource(); tile = nil; failed = false; return }
        let source: CGSize
        if file.width > 0 && file.height > 0 {
            source = CGSize(width: file.width, height: file.height)
        } else {
            source = try await DiaryImages.sourceSize(file, in: vault)
        }
        let fit = min(size.width / source.width, size.height / source.height)
        let factor = min(1, fit * max(1, scale) * zoom)
        let pixels = Int(ceil(max(source.width, source.height) * factor))
        if pixels <= max(image.width, image.height) + 1 {
            releaseSource()
            tile = nil
        } else if pixels <= 4096 && source.width * source.height * factor * factor <= 7_000_000 {
            releaseSource()
            let detailed = try await DiaryImages.load(file, in: vault, pixels: pixels,
                                                       priority: 3, cacheResult: false)
            try Task.checkCancellation()
            guard vault.session.openID == access, self.image != nil else { throw CancellationError() }
            self.image = detailed
            tile = nil
        } else {
            let longest = max(source.width * rect.width, source.height * rect.height)
            let required = min(4096, max(1, Int(ceil(longest * factor))))
            // The view already requests 15% of extra detail. Reuse it until
            // the visible area (plus a small lead) reaches the edge.
            let density = min(factor, CGFloat(required) / max(1, longest))
            if let tile, tile.rect.contains(visible ?? rect),
               CGFloat(tile.image.width) + 1 >= source.width * tile.rect.width * density,
               CGFloat(tile.image.height) + 1 >= source.height * tile.rect.height * density { return }
            let reader = regionReader ?? ImageRegionReader()
            regionReader = reader
            let slice = try await DiaryImages.loadRegion(file, in: vault, normalizedRect: rect,
                                                        maxPixels: required, reader: reader)
            try Task.checkCancellation()
            guard vault.session.openID == access, regionReader === reader else { throw CancellationError() }
            tile = (slice, rect)
        }
        failed = false
    }
}

final class PhotoZoomView: UIScrollView, UIScrollViewDelegate {
    let photo = UIImageView()
    let tile = UIImageView()
    var onZoomChange: ((PhotoZoomView, CGFloat, CGRect, CGRect?) -> Void)?
    private var lastRequest: CFTimeInterval = 0
    private var previousSize = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != previousSize {
            previousSize = bounds.size
            zoomScale = 1
            photo.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            clearTile()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if pinchGestureRecognizer?.state == .changed { requestMovingDetail() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isDragging && !isZooming { requestMovingDetail() }
    }

    private func requestMovingDetail() {
        let now = CACurrentMediaTime()
        guard zoomScale > 1.02, now - lastRequest > 0.09 else { return }
        lastRequest = now
        notifyZoomState()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        notifyZoomState()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        notifyZoomState()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { notifyZoomState() }
    }

    func applyZoomedImage(_ image: CGImage) {
        let savedScale = zoomScale
        let savedOffset = contentOffset
        let savedFrame = photo.frame
        photo.image = UIImage(cgImage: image)
        photo.frame = savedFrame
        zoomScale = savedScale
        contentOffset = savedOffset
        clearTile()
    }

    func applyRegionTile(_ image: CGImage, normalizedRect: CGRect) {
        guard let fitted = fittedImageRect(), !fitted.isEmpty else { return }
        tile.image = UIImage(cgImage: image)
        tile.frame = CGRect(
            x: fitted.minX + normalizedRect.minX * fitted.width,
            y: fitted.minY + normalizedRect.minY * fitted.height,
            width: normalizedRect.width * fitted.width,
            height: normalizedRect.height * fitted.height
        )
        tile.isHidden = false
    }

    func clearTile() {
        tile.image = nil
        tile.isHidden = true
    }

    func visibleNormalizedRect(for target: CGRect? = nil, margin: CGFloat = 0.15) -> CGRect {
        guard let fitted = fittedImageRect(), !fitted.isEmpty else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let visibleInPhoto = target ?? convert(bounds, to: photo)
        let clipped = visibleInPhoto.intersection(fitted)
        guard !clipped.isEmpty else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let padX = (clipped.width / fitted.width) * margin
        let padY = (clipped.height / fitted.height) * margin
        let rect = CGRect(
            x: (clipped.minX - fitted.minX) / fitted.width - padX,
            y: (clipped.minY - fitted.minY) / fitted.height - padY,
            width: clipped.width / fitted.width + padX * 2,
            height: clipped.height / fitted.height + padY * 2
        )
        return rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private func fittedImageRect() -> CGRect? {
        guard let size = photo.image?.size, size.width > 0, size.height > 0,
              photo.bounds.width > 0, photo.bounds.height > 0 else { return nil }
        let scale = min(photo.bounds.width / size.width, photo.bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (photo.bounds.width - w) / 2, y: (photo.bounds.height - h) / 2, width: w, height: h)
    }

    private func notifyZoomState() {
        onZoomChange?(self, zoomScale, visibleNormalizedRect(), nil)
    }

    @objc func zoomIn(_ tap: UITapGestureRecognizer) {
        zoomIn(at: tap.location(in: photo))
    }

    func zoomIn(at point: CGPoint) {
        if zoomScale > 1 {
            setZoomScale(1, animated: true)
            return
        }
        let factor = min(2.5, maximumZoomScale)
        let size = CGSize(width: bounds.width / factor, height: bounds.height / factor)
        let target = CGRect(x: max(0, min(point.x - size.width / 2, photo.bounds.width - size.width)),
                            y: max(0, min(point.y - size.height / 2, photo.bounds.height - size.height)),
                            width: size.width, height: size.height)
        // Double-tap has a known destination. Keep the current image sharp
        // until the destination pixels are in the view hierarchy.
        onZoomChange?(self, factor, visibleNormalizedRect(for: target), target)
    }

    func display(_ image: CGImage?, detail: (image: CGImage, rect: CGRect)?) {
        guard let image else {
            photo.image = nil
            clearTile()
            return
        }
        if photo.image?.cgImage !== image { applyZoomedImage(image) }
        if let detail {
            applyRegionTile(detail.image, normalizedRect: detail.rect)
        } else {
            clearTile()
        }
    }
}

struct ImageViewer: View {
    let photo: PhotoPresentation
    let vault: MediaVault
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @State private var registration = UUID()
    @State private var detailTask: Task<Void, Never>?
    @State private var detailFailed = false
    private var active: Bool { phase == .active && lock?.covered != true }

    var body: some View {
        GeometryReader { bounds in
            ZStack {
                (scheme == .dark ? Color.black : WritingInk.paper).ignoresSafeArea()
                PhotoZoom(image: photo.image, tile: photo.tile, onZoomChange: refreshZoomDetail)
                    .colorMultiply(photo.drawing ? WritingInk.strokes : .white)
                if photo.failed || detailFailed {
                    Text("图片暂时无法读取").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15))
                        .frame(width: 44, height: 44)
                        .glassEffect(in: Circle())
                }
                .accessibilityLabel("关闭图片")
                .accessibilityIdentifier("media.close")
                .padding(12)
            }
            .onChange(of: bounds.size, initial: true) { _, size in
                lock?.trackMedia(registration, clear: {
                    detailTask?.cancel()
                    photo.clear()
                }) {
                    await photo.restore(in: vault, size: size, scale: scale)
                }
            }
            .onChange(of: active) { _, value in
                if !value { detailTask?.cancel(); photo.releaseSource() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                photo.releaseSource()
            }
            .onDisappear {
                lock?.forgetMedia(registration)
                detailTask?.cancel()
                photo.clear()
            }
        }
    }

    private func refreshZoomDetail(_ view: PhotoZoomView, zoom: CGFloat, rect: CGRect, target: CGRect?) {
        guard active else { return }
        detailTask?.cancel()
        let size = view.bounds.size
        let visible = view.visibleNormalizedRect(for: target, margin: 0.04)
        detailTask = Task { [weak view] in
            do {
                try await photo.prepare(in: vault, size: size, scale: scale, zoom: zoom, rect: rect, visible: visible)
                try Task.checkCancellation()
                guard active, let view, !vault.session.locked else { return }
                detailFailed = false
                if let target, !view.isZooming, !view.isDragging, view.zoomScale == 1 {
                    view.display(photo.image, detail: photo.tile)
                    view.zoom(to: target, animated: true)
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { detailFailed = true }
            }
        }
    }

    private struct PhotoZoom: UIViewRepresentable {
        let image: CGImage?
        let tile: (image: CGImage, rect: CGRect)?
        let onZoomChange: (PhotoZoomView, CGFloat, CGRect, CGRect?) -> Void

        func makeUIView(context: Context) -> PhotoZoomView {
            let view = PhotoZoomView()
            view.photo.contentMode = .scaleAspectFit
            view.tile.contentMode = .scaleAspectFit
            view.tile.isHidden = true
            view.photo.addSubview(view.tile)
            view.addSubview(view.photo)
            view.delegate = view
            view.maximumZoomScale = 5
            view.showsVerticalScrollIndicator = false
            view.showsHorizontalScrollIndicator = false
            view.onZoomChange = onZoomChange
            let doubleTap = UITapGestureRecognizer(target: view, action: #selector(PhotoZoomView.zoomIn(_:)))
            doubleTap.numberOfTapsRequired = 2
            view.addGestureRecognizer(doubleTap)
            return view
        }

        func updateUIView(_ uiView: PhotoZoomView, context: Context) {
            uiView.onZoomChange = onZoomChange
            uiView.display(image, detail: tile)
        }
    }
}
