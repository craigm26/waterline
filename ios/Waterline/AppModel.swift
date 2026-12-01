import Foundation
import CoreLocation
import SwiftUI

/// Shared state: where you are (GPS) or the spot you pinned on the map, and the report for it.
@MainActor
final class AppModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Tab: Hashable { case here, map, cameras, ar }

    struct QuickPlace: Identifiable, Hashable {
        let id: String
        let name: String
        let lat: Double
        let lon: Double
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    static let quickPlaces: [QuickPlace] = [
        QuickPlace(id: "la", name: "Los Angeles", lat: 34.0522, lon: -118.2437),
        QuickPlace(id: "palisades", name: "Palisades / PCH", lat: 34.0450, lon: -118.5500),
        QuickPlace(id: "eaton", name: "Altadena / Eaton", lat: 34.1897, lon: -118.1312),
        QuickPlace(id: "sepulveda", name: "Sepulveda Basin", lat: 34.1680, lon: -118.4750),
        QuickPlace(id: "longbeach", name: "Long Beach / Ballona", lat: 33.7701, lon: -118.1937),
        QuickPlace(id: "sf", name: "San Francisco", lat: 37.7636, lon: -122.4148),
        QuickPlace(id: "sac", name: "Sacramento", lat: 38.5816, lon: -121.4944),
        QuickPlace(id: "oak", name: "Oakland", lat: 37.8044, lon: -122.2712),
        QuickPlace(id: "marin", name: "Marin / 101", lat: 37.8913, lon: -122.5177),
        QuickPlace(id: "nola", name: "New Orleans", lat: 29.9511, lon: -90.0715),
        QuickPlace(id: "miami", name: "Miami", lat: 25.7617, lon: -80.1918),
        QuickPlace(id: "nyc", name: "New York", lat: 40.7033, lon: -74.0170),
        QuickPlace(id: "houston", name: "Houston", lat: 29.7604, lon: -95.3698),
    ]

    @Published var tab: Tab = .here
    @Published var gps: CLLocationCoordinate2D?
    @Published var gpsAccuracyM: Double?
    @Published var pinned: CLLocationCoordinate2D?
    @Published var report: SpotReport?
    @Published var activeAlerts: [NWSAlert] = []
    @Published var laIntel: LAFloodIntel.Summary?
    @Published var loading = false
    @Published var locationDenied = false
    @Published var arScenarioID: String?
    /// Vision Pro: the depth shown in the room, and whether a timeline is playing.
    @Published var roomDepthFt: Double?
    @Published var roomPlaying = false

    private let manager = CLLocationManager()
    private var reportedAt: CLLocationCoordinate2D?
    private var job: Task<Void, Never>?

    var target: CLLocationCoordinate2D? { pinned ?? gps }
    var usingPin: Bool { pinned != nil }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 15
    }

    func start() {
        #if DEBUG
        // Simulator screenshots: WL_PIN="37.7636,-122.4148" WL_TAB=map|ar. See ios/README.md.
        let env = ProcessInfo.processInfo.environment
        if let t = env["WL_TAB"] { tab = t == "map" ? .map : t == "ar" ? .ar : .here }
        if let p = env["WL_PIN"]?.split(separator: ",").compactMap({ Double($0) }), p.count == 2, pinned == nil {
            pin(.init(latitude: p[0], longitude: p[1]))
        }
        #endif
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: locationDenied = true
        default: manager.startUpdatingLocation()
        }
    }

    func pin(_ c: CLLocationCoordinate2D) { pinned = c; refresh(force: true) }
    func unpin() { pinned = nil; refresh(force: true) }

    /// Rebuild the report when the target moved more than 40 m, or when forced.
    func refresh(force: Bool = false) {
        guard let t = target else { return }
        if !force, let last = reportedAt, Geo.distance(last, t) < 40 { return }
        reportedAt = t
        laIntel = LAFloodIntel.summary(at: t)
        job?.cancel()
        loading = true
        job = Task {
            let r = await SpotReport.build(at: t)
            guard !Task.isCancelled else { return }
            report = r
            activeAlerts = r.alerts
            laIntel = r.laIntel
            loading = false
            if arScenarioID == nil || !r.scenarios.contains(where: { $0.id == arScenarioID }) {
                arScenarioID = r.scenarios.first(where: { $0.depthFt != nil && !$0.isStressTest })?.id ?? r.scenarios.first?.id
            }
        }
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            locationDenied = (s == .denied || s == .restricted)
            if s == .authorizedWhenInUse || s.rawValue == 3 { manager.startUpdatingLocation() }   // 3 = always, unavailable by name on visionOS
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Vision Pro locates by Wi-Fi, so its fixes are looser than a phone's GPS.
        #if os(visionOS)
        let worst = 500.0
        #else
        let worst = 100.0
        #endif
        guard let l = locations.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < worst else { return }
        let c = l.coordinate, acc = l.horizontalAccuracy
        Task { @MainActor in
            gps = c
            gpsAccuracyM = acc
            if pinned == nil { refresh() }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}
}
