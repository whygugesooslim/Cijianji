import Combine
import Foundation
import Synchronization
#if os(iOS)
import UIKit
#endif

/// Power, temperature and memory apply to the process, even with several
/// windows. Each consumer keeps its own cache, frame rate or transfer budget.
@MainActor
final class ResourceLimits {
    static let shared = ResourceLimits()

    struct State: Equatable, Sendable {
        var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        var thermal = ProcessInfo.processInfo.thermalState
        var memoryPressure = false

        var limited: Bool {
            lowPower || thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue || memoryPressure
        }
    }

    // A running transfer can read the latest budget between batches without
    // waiting for a window to redraw or making a round trip to the main actor.
    private nonisolated static let snapshot = Mutex(State())
    nonisolated static var current: State { snapshot.withLock { $0 } }
    let changes = PassthroughSubject<State, Never>()
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    private var subscriptions = Set<AnyCancellable>()
    private var systemPressure = false

    private init() {
        let center = NotificationCenter.default
        center.publisher(for: .NSProcessInfoPowerStateDidChange)
            .merge(with: center.publisher(for: ProcessInfo.thermalStateDidChangeNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        #if os(iOS)
        center.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .merge(with: center.publisher(for: UIApplication.willEnterForegroundNotification))
            .sink { [weak self] note in
                self?.refresh(memoryPressure: note.name == UIApplication.didReceiveMemoryWarningNotification)
            }
            .store(in: &subscriptions)
        #endif
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            updateSystemPressure(!pressure.data.isDisjoint(with: [.warning, .critical]))
        }
        pressure.resume()
        refresh()
    }

    func updateSystemPressure(_ active: Bool) {
        systemPressure = active
        refresh(memoryPressure: active)
    }

    func refresh(memoryPressure: Bool? = nil) {
        // Returning to the foreground clears a UIKit warning, but cannot
        // override an outstanding pressure signal from the system.
        let state = State(memoryPressure: systemPressure || (memoryPressure ?? Self.current.memoryPressure))
        Self.snapshot.withLock { $0 = state }
        changes.send(state)
    }
}
