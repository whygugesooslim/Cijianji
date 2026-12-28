import MapKit
import CoreLocation

/// Coordinates are transient. Only a display name enters a passage.
@MainActor
final class Places: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var requests: [UUID: (String) -> Void] = [:]
    private var last: CLLocation?
    private var lookups: [UUID: (request: MKReverseGeocodingRequest, recipients: [(String) -> Void])] = [:]
    // UIKit may release a window from a run-loop callback outside a Swift
    // task. The request owns its waiter and needs no actor hop to finish it.
    private final class NearbyRequest {
        let id: UUID
        private var waiter: CheckedContinuation<[NearbyPlace]?, Never>?
        let timeout: Task<Void, Never>
        var search: MKLocalSearch?

        init(id: UUID, waiter: CheckedContinuation<[NearbyPlace]?, Never>, timeout: Task<Void, Never>) {
            self.id = id
            self.waiter = waiter
            self.timeout = timeout
        }

        func finish(_ places: [NearbyPlace]?) {
            guard let waiter else { return }
            self.waiter = nil
            timeout.cancel()
            if places == nil { search?.cancel() }
            waiter.resume(returning: places)
        }

        deinit { finish(nil) }
    }
    private var nearbyRequest: NearbyRequest?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func askOnLaunch() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    private var authorized: Bool {
        #if os(macOS)
        manager.authorizationStatus == .authorizedAlways
        #else
        manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
        #endif
    }

    func capture(for id: UUID, completion: @escaping (String) -> Void) {
        if authorized {
            requests[id] = completion
            manager.requestLocation()
        } else if manager.authorizationStatus == .notDetermined {
            requests[id] = completion
            manager.requestWhenInUseAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if authorized {
                if !requests.isEmpty || (nearbyRequest != nil && nearbyRequest?.search == nil) {
                    self.manager.requestLocation()
                }
            } else if self.manager.authorizationStatus != .notDetermined {
                forget()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor [weak self] in self?.received(location) }
    }

    private func received(_ point: CLLocation?) {
        guard let point else {
            requests.removeAll()
            if nearbyRequest?.search == nil { finishNearby([]) }
            return
        }
        if let nearbyRequest, nearbyRequest.search == nil { search(at: point, id: nearbyRequest.id) }
        guard !requests.isEmpty else { return }
        let recipients = Array(requests.values)
        requests.removeAll()
        last = point
        guard let request = MKReverseGeocodingRequest(location: point) else { return }
        request.preferredLocale = Locale(identifier: "zh-Hans")
        let id = UUID()
        lookups[id] = (request, recipients)
        request.getMapItems { [weak self] items, _ in
            guard let lookup = self?.lookups.removeValue(forKey: id),
                  let city = items?.first?.addressRepresentations?.cityName, !city.isEmpty else { return }
            lookup.recipients.forEach { $0(city) }
        }
    }

    // One waiter spans both the location fix and the optional points-of-interest search.
    // Cancellation is distinct from an empty result, so leaving the page never shows an error.
    func nearby() async -> [NearbyPlace]? {
        guard !Task.isCancelled else { return nil }
        guard authorized else { return [] }
        cancelNearby()
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                guard !Task.isCancelled else { waiter.resume(returning: nil); return }
                // A missing location or map callback must not strand the waiter.
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard self?.nearbyRequest?.id == id else { return }
                    self?.cancelNearby()
                }
                nearbyRequest = NearbyRequest(id: id, waiter: waiter, timeout: timeout)
                if let last, abs(last.timestamp.timeIntervalSinceNow) < 90 {
                    search(at: last, id: id)
                } else {
                    manager.requestLocation()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.nearbyRequest?.id == id { self?.cancelNearby() }
            }
        }
    }

    private func search(at point: CLLocation, id: UUID) {
        let request = MKLocalPointsOfInterestRequest(center: point.coordinate, radius: 1200)
        let search = MKLocalSearch(request: request)
        nearbyRequest?.search = search
        search.start { [weak self] result, _ in
            guard let self, nearbyRequest?.id == id else { return }
            let places = (result?.mapItems ?? []).compactMap { item -> NearbyPlace? in
                guard let name = item.name else { return nil }
                return NearbyPlace(city: item.addressRepresentations?.cityName, name: name)
            }
            finishNearby(places)
        }
    }

    private func finishNearby(_ places: [NearbyPlace]?) {
        guard let pending = nearbyRequest else { return }
        nearbyRequest = nil
        // A first-stroke city request may still need the same one-shot fix.
        if places == nil && pending.search == nil && requests.isEmpty { manager.stopUpdatingLocation() }
        pending.finish(places)
    }

    func cancelNearby() { finishNearby(nil) }

    func forget() {
        cancelNearby()
        if !requests.isEmpty { manager.stopUpdatingLocation() }
        requests.removeAll()
        let pending = lookups.values
        lookups.removeAll()
        for lookup in pending { lookup.request.cancel() }
        last = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in self?.received(nil) }
    }
}

struct NearbyPlace: Identifiable {
    let id = UUID()
    let city: String?
    let name: String
}
