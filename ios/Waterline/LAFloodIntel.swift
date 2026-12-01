import Foundation
import CoreLocation
import SwiftUI

// MARK: - Bundled Los Angeles Flood Intelligence (`Resources/la_flood.json`)

struct LAFloodData: Decodable {
    struct Bounds: Decodable {
        let min_lat: Double
        let max_lat: Double
        let min_lon: Double
        let max_lon: Double

        func contains(_ c: CLLocationCoordinate2D) -> Bool {
            (min_lat...max_lat).contains(c.latitude) && (min_lon...max_lon).contains(c.longitude)
        }
    }

    struct DebrisGuidance: Decodable {
        let fresh_scar_in_per_hr: Double
        let fresh_scar_note: String
        let maturing_scar_in_per_hr: Double
        let maturing_scar_note: String
        let source: String
    }

    struct SystemSummary: Decodable {
        let agency: String
        let debris_basins: String
        let major_dams: String
        let open_channels: String
        let storm_drains: String
        let debris_flow_guidance: DebrisGuidance
    }

    struct Watershed: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let kind: String
        let lat: Double
        let lon: Double
        let length_mi: String
        let drainage_sq_mi: String
        let status: String
        let summary: String
        let gauges: [String]
        let source_url: String?

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        var sourceURL: URL? { source_url.flatMap(URL.init(string:)) }
    }

    struct BurnScar: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let fire_date: String
        let acres: Int
        let lat: Double
        let lon: Double
        let radius_m: Double
        let communities: String
        let drainages: [String]
        let debris_basins: [String]
        let threshold_in_hr: String
        let source_url: String?

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        var sourceURL: URL? { source_url.flatMap(URL.init(string:)) }
        var formattedAcres: String {
            let fmt = NumberFormatter()
            fmt.numberStyle = .decimal
            return (fmt.string(from: NSNumber(value: acres)) ?? "\(acres)") + " acres"
        }
    }

    struct Hotspot: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let category: String
        let lat: Double
        let lon: Double
        let roads: String
        let summary: String

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    struct Resource: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let category: String
        let detail: String
        let url: String

        var linkURL: URL? { URL(string: url) }
    }

    let schema: String
    let region_name: String
    let la_county_bbox: Bounds
    let system_summary: SystemSummary
    let watersheds: [Watershed]
    let burn_scars: [BurnScar]
    let hotspots: [Hotspot]
    let resources: [Resource]
}

/// Decodes bundled `la_flood.json` and computes nearby Los Angeles burn scars,
/// watersheds/dams, and chronic flood hotspots for a coordinate.
enum LAFloodIntel {
    struct NearScar: Identifiable, Hashable {
        let scar: LAFloodData.BurnScar
        let miles: Double
        var id: String { scar.id }
    }

    struct NearWatershed: Identifiable, Hashable {
        let watershed: LAFloodData.Watershed
        let miles: Double
        var id: String { watershed.id }
    }

    struct NearHotspot: Identifiable, Hashable {
        let hotspot: LAFloodData.Hotspot
        let miles: Double
        var id: String { hotspot.id }
    }

    struct Summary {
        let regionName: String
        let system: LAFloodData.SystemSummary
        let nearestScars: [NearScar]
        let nearestWatersheds: [NearWatershed]
        let nearestHotspots: [NearHotspot]
        let resources: [LAFloodData.Resource]
    }

    static let shared: LAFloodData? = {
        guard let url = Bundle.main.url(forResource: "la_flood", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LAFloodData.self, from: data)
    }()

    static func isInLA(_ c: CLLocationCoordinate2D) -> Bool {
        if let bounds = shared?.la_county_bbox {
            return bounds.contains(c)
        }
        return (33.65...34.55).contains(c.latitude) && (-118.96...(-117.60)).contains(c.longitude)
    }

    private static func miles(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        Geo.distance(a, b) / 1609.344
    }

    static func nearestBurnScars(to c: CLLocationCoordinate2D, withinMiles: Double = 45, limit: Int = 4) -> [NearScar] {
        guard let scars = shared?.burn_scars else { return [] }
        return scars
            .map { NearScar(scar: $0, miles: miles(c, $0.coordinate)) }
            .filter { $0.miles <= withinMiles }
            .sorted { $0.miles < $1.miles }
            .prefix(limit)
            .map { $0 }
    }

    static func nearestWatersheds(to c: CLLocationCoordinate2D, withinMiles: Double = 35, limit: Int = 3) -> [NearWatershed] {
        guard let watersheds = shared?.watersheds else { return [] }
        return watersheds
            .map { NearWatershed(watershed: $0, miles: miles(c, $0.coordinate)) }
            .filter { $0.miles <= withinMiles }
            .sorted { $0.miles < $1.miles }
            .prefix(limit)
            .map { $0 }
    }

    static func nearestHotspots(to c: CLLocationCoordinate2D, withinMiles: Double = 25, limit: Int = 4) -> [NearHotspot] {
        guard let hotspots = shared?.hotspots else { return [] }
        return hotspots
            .map { NearHotspot(hotspot: $0, miles: miles(c, $0.coordinate)) }
            .filter { $0.miles <= withinMiles }
            .sorted { $0.miles < $1.miles }
            .prefix(limit)
            .map { $0 }
    }

    static func summary(at c: CLLocationCoordinate2D) -> Summary? {
        guard isInLA(c), let data = shared else { return nil }
        return Summary(
            regionName: data.region_name,
            system: data.system_summary,
            nearestScars: nearestBurnScars(to: c, withinMiles: 55, limit: 4),
            nearestWatersheds: nearestWatersheds(to: c, withinMiles: 35, limit: 3),
            nearestHotspots: nearestHotspots(to: c, withinMiles: 25, limit: 4),
            resources: data.resources
        )
    }
}

// MARK: - Live NWS Active Alerts (`api.weather.gov/alerts/active?point=lat,lon`)

struct NWSAlert: Identifiable, Hashable {
    let id: String
    let event: String
    let severity: String
    let urgency: String
    let certainty: String
    let headline: String?
    let description: String?
    let instruction: String?
    let areaDesc: String?
    let senderName: String?
    let effective: Date?
    let expires: Date?
    let ends: Date?

    var effectiveEnd: Date? { ends ?? expires }

    var severityRank: Int {
        switch severity.lowercased() {
        case "extreme": return 4
        case "severe": return 3
        case "moderate": return 2
        case "minor": return 1
        default: return 0
        }
    }

    var isFloodRelated: Bool {
        let e = event.lowercased()
        return e.contains("flood") || e.contains("debris") || e.contains("surf")
            || e.contains("coastal") || e.contains("hydro") || e.contains("tsunami")
            || e.contains("surge") || e.contains("rain")
    }

    var isSevereFloodWarning: Bool {
        let e = event.lowercased()
        let isWarning = e.contains("warning")
        let isFloodOrDebris = e.contains("flood") || e.contains("debris")
        return isWarning && isFloodOrDebris && severityRank >= 3
    }

    var tint: Color {
        let e = event.lowercased()
        if severityRank >= 4 || (e.contains("flash flood") && e.contains("warning")) { return .red }
        if severityRank >= 3 || e.contains("warning") { return .red }
        if severityRank == 2 || e.contains("watch") { return .orange }
        if severityRank == 1 || e.contains("advisory") { return .yellow }
        return .blue
    }

    var expiresLabel: String? {
        guard let d = effectiveEnd else { return nil }
        return "Until " + SpotReport.day.string(from: d)
    }

    var compactSummary: String? {
        if let h = headline?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty {
            return h
        }
        if let d = description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
            return d.components(separatedBy: "\n\n").first?.replacingOccurrences(of: "\n", with: " ")
        }
        return nil
    }

    /// Official human-readable NWS page for this coordinate (avoids sending users to raw GeoJSON).
    func officialURL(for c: CLLocationCoordinate2D) -> URL {
        if let sender = senderName?.lowercased(), sender.contains("los angeles") || sender.contains("oxnard") {
            return URL(string: "https://www.weather.gov/lox/")!
        }
        let s = String(format: "https://forecast.weather.gov/MapClick.php?lat=%.4f&lon=%.4f", c.latitude, c.longitude)
        return URL(string: s) ?? URL(string: "https://www.weather.gov/")!
    }
}

enum NWSAlerts {
    private struct Feed: Decodable {
        struct Feature: Decodable {
            struct Props: Decodable {
                let id: String?
                let event: String?
                let status: String?
                let messageType: String?
                let severity: String?
                let urgency: String?
                let certainty: String?
                let headline: String?
                let description: String?
                let instruction: String?
                let areaDesc: String?
                let senderName: String?
                let effective: String?
                let expires: String?
                let ends: String?
            }
            let id: String?
            let properties: Props
        }
        let features: [Feature]
    }

    private static func parseISO(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    /// Fetch live active NWS alerts at a US coordinate. Returns `[]` cleanly on offline/error;
    /// never fabricates alerts.
    static func load(at c: CLLocationCoordinate2D) async -> [NWSAlert] {
        guard let url = URL(string: String(format: "https://api.weather.gov/alerts/active?point=%.4f,%.4f", c.latitude, c.longitude)) else {
            return []
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(Net.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let feed = try JSONDecoder().decode(Feed.self, from: data)
            let now = Date()
            var seen = Set<String>()
            let parsed: [NWSAlert] = feed.features.compactMap { f in
                let p = f.properties
                guard let event = p.event, !event.isEmpty else { return nil }
                if let status = p.status, status.lowercased() != "actual" { return nil }
                if let msg = p.messageType, msg.lowercased() == "cancel" { return nil }
                let expires = parseISO(p.expires)
                let ends = parseISO(p.ends)
                if let end = ends ?? expires, end < now { return nil }
                let alertID = p.id ?? f.id ?? "\(event)-\(p.expires ?? "")"
                guard seen.insert(alertID).inserted else { return nil }
                return NWSAlert(
                    id: alertID,
                    event: event,
                    severity: p.severity ?? "Unknown",
                    urgency: p.urgency ?? "",
                    certainty: p.certainty ?? "",
                    headline: p.headline,
                    description: p.description,
                    instruction: p.instruction,
                    areaDesc: p.areaDesc,
                    senderName: p.senderName,
                    effective: parseISO(p.effective),
                    expires: expires,
                    ends: ends
                )
            }
            return parsed.sorted { a, b in
                if a.severityRank != b.severityRank { return a.severityRank > b.severityRank }
                if a.isFloodRelated != b.isFloodRelated { return a.isFloodRelated && !b.isFloodRelated }
                return (a.effectiveEnd ?? .distantFuture) < (b.effectiveEnd ?? .distantFuture)
            }
        } catch {
            return []
        }
    }
}

// MARK: - Map POI builders for LA burn scars & chronic flood hotspots

extension POI {
    static func burnScar(_ s: LAFloodData.BurnScar) -> POI {
        var p = POI(
            id: "la-scar-\(s.id)",
            kind: .burnScar,
            title: s.name,
            value: "\(s.fire_date) · \(s.formattedAcres)",
            coordinate: s.coordinate,
            severity: 3,
            gauge: nil
        )
        p.what = "Post-wildfire burn scar and debris-flow hazard zone (\(s.fire_date), \(s.formattedAcres))."
        p.why = "Fire-stripped slopes repel water and shed fast-moving mud, ash, and boulder slurries down steep canyons during intense rain."
        p.facts = [
            .init(label: "Fire date", value: s.fire_date, provenance: .official),
            .init(label: "Burned area", value: s.formattedAcres, provenance: .official),
            .init(label: "Rainfall trigger", value: s.threshold_in_hr, provenance: .official),
            .init(label: "Communities", value: s.communities, provenance: .official),
            .init(label: "Funnel canyons", value: s.drainages.joined(separator: ", "), provenance: .official),
            .init(label: "Debris basins / defenses", value: s.debris_basins.joined(separator: "; "), provenance: .official)
        ]
        p.notes = [
            "USGS / NWS LOX guidance: fresh scars (<1 yr) can trigger debris flows around 0.50 in/hr; maturing 1–2 yr scars around 0.75–0.90 in/hr.",
            "Screening reference only — follow official NWS LOX warnings and Genasys Protect evacuation orders."
        ]
        p.source = .init(
            name: "USGS Post-Fire Debris-Flow Assessments & CAL FIRE",
            url: s.sourceURL ?? URL(string: "https://landslides.usgs.gov/hazards/postfire_debrisflow/")
        )
        return p
    }

    static func floodHotspot(_ h: LAFloodData.Hotspot) -> POI {
        var p = POI(
            id: "la-hot-\(h.id)",
            kind: .floodHotspot,
            title: h.name,
            value: h.category,
            coordinate: h.coordinate,
            severity: 2,
            gauge: nil
        )
        p.what = "Known Los Angeles chronic \(h.category.lowercased()) flood & closure corridor."
        p.why = h.summary
        p.facts = [
            .init(label: "Hazard type", value: h.category, provenance: .official),
            .init(label: "Affected roads", value: h.roads, provenance: .official)
        ]
        p.notes = [
            "Check Caltrans D7 QuickMap (quickmap.dot.ca.gov) and LACDPW Road Closures before driving; never drive through flooded roadways."
        ]
        p.source = .init(
            name: "Caltrans District 7 QuickMap & LA County Public Works",
            url: URL(string: "https://quickmap.dot.ca.gov/")
        )
        return p
    }
}
