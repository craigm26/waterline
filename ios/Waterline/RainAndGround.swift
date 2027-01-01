import Foundation
import CoreLocation

/// NWS gridpoint rain forecast for any US spot (api.weather.gov), summed over the next 24 and 72 hours.
struct RainOutlook {
    let next24In: Double
    let next72In: Double
    let chance24Pct: Int
    let updated: String
    let source: URL
    /// Forecast by the hour for the next 24 hours, in.
    var hourlyNext24In: [Double] = []
    /// The same for the next 72 hours.
    var hourlyNext72In: [Double] = []
    var observationStations: String?

    private struct Points: Decodable { struct P: Decodable { let forecastGridData: String; let observationStations: String? }; let properties: P }
    private struct Grid: Decodable {
        struct Series: Decodable { struct V: Decodable { let validTime: String; let value: Double? }; let values: [V] }
        struct P: Decodable { let updateTime: String?; let quantitativePrecipitation: Series; let probabilityOfPrecipitation: Series }
        let properties: P
    }

    static func load(_ c: CLLocationCoordinate2D) async throws -> RainOutlook {
        let pts: Points = try await Net.json(URL(string: String(format: "https://api.weather.gov/points/%.4f,%.4f", c.latitude, c.longitude))!,
                                             accept: "application/geo+json")
        let url = URL(string: pts.properties.forecastGridData)!
        let g: Grid = try await Net.json(url, accept: "application/geo+json")
        let now = Date()
        func sum(_ hours: Double) -> Double {
            g.properties.quantitativePrecipitation.values.reduce(0) { acc, v in
                guard let sp = span(v.validTime), let mm = v.value, sp.1 > 0 else { return acc }
                let t0 = sp.0, h = sp.1
                let start = max(t0, now), end = min(t0.addingTimeInterval(h * 3600), now.addingTimeInterval(hours * 3600))
                guard end > start else { return acc }
                return acc + mm * end.timeIntervalSince(start) / (h * 3600)
            } / 25.4
        }
        let pop = g.properties.probabilityOfPrecipitation.values.compactMap { v -> Double? in
            guard let sp = span(v.validTime), sp.0.addingTimeInterval(sp.1 * 3600) > now, sp.0 < now.addingTimeInterval(86400) else { return nil }
            return v.value
        }.max() ?? 0
        func hour(_ i: Int) -> Double {
            let a = now.addingTimeInterval(Double(i) * 3600), b = a.addingTimeInterval(3600)
            return g.properties.quantitativePrecipitation.values.reduce(0) { acc, v in
                guard let sp = span(v.validTime), let mm = v.value, sp.1 > 0 else { return acc }
                let start = max(sp.0, a), end = min(sp.0.addingTimeInterval(sp.1 * 3600), b)
                return end > start ? acc + mm * end.timeIntervalSince(start) / (sp.1 * 3600) / 25.4 : acc
            }
        }
        return RainOutlook(next24In: sum(24), next72In: sum(72), chance24Pct: Int(pop), updated: g.properties.updateTime ?? "", source: url,
                           hourlyNext24In: (0..<24).map(hour), hourlyNext72In: (0..<72).map(hour), observationStations: pts.properties.observationStations)
    }

    /// "2026-11-06T18:00:00+00:00/P1DT6H" -> (start, hours)
    static func span(_ s: String) -> (Date, Double)? {
        let parts = s.split(separator: "/")
        guard parts.count == 2, let t0 = ISO8601DateFormatter().date(from: String(parts[0])) else { return nil }
        var d = String(parts[1]).dropFirst()   // drop "P"
        var hours = 0.0
        if let i = d.firstIndex(of: "D") { hours += 24 * (Double(d[d.startIndex..<i]) ?? 0); d = d[d.index(after: i)...] }
        if d.first == "T" { d = d.dropFirst() }
        if let i = d.firstIndex(of: "H") { hours += Double(d[d.startIndex..<i]) ?? 0 }
        return (t0, hours)
    }
}

/// Ground elevation where you stand. Online: USGS 3DEP (1 m lidar in SF). Offline in SF: the
/// bundled 5 m grid. Two USGS services read the same surface and the first answer wins: the point
/// service (EPQS) took 6 to 30 s on Dec 31 2026 where the image service mostly took about 1. They agreed
/// to 0.01 ft at four test spots.
enum GroundElevation {
    struct Result { let navd88Ft: Double; let source: String }

    private struct EPQS: Decodable {
        let value: Double?
        enum K: String, CodingKey { case value }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            if let v = try? c.decode(Double.self, forKey: .value) { value = v }
            else if let s = try? c.decode(String.self, forKey: .value) { value = Double(s) }
            else { value = nil }
        }
    }

    private struct Pixel: Decodable { let value: String? }

    private static func epqs(_ c: CLLocationCoordinate2D) async -> Double? {
        let url = URL(string: String(format: "https://epqs.nationalmap.gov/v1/json?x=%.6f&y=%.6f&wkid=4326&units=Feet&includeDate=false", c.longitude, c.latitude))!
        guard let r: EPQS = try? await Net.json(url), let v = r.value, v > -1000 else { return nil }
        return v
    }

    private static func imageServer(_ c: CLLocationCoordinate2D) async -> Double? {
        var u = URLComponents(string: "https://elevation.nationalmap.gov/arcgis/rest/services/3DEPElevation/ImageServer/identify")!
        u.queryItems = [.init(name: "geometry", value: String(format: "{\"x\":%.6f,\"y\":%.6f,\"spatialReference\":{\"wkid\":4326}}", c.longitude, c.latitude)),
                        .init(name: "geometryType", value: "esriGeometryPoint"), .init(name: "returnGeometry", value: "false"),
                        .init(name: "returnCatalogItems", value: "false"), .init(name: "f", value: "json")]
        // "NoData" outside the survey doesn't parse, so it stays nil.
        guard let r: Pixel = try? await Net.json(u.url!), let m = r.value.flatMap(Double.init), m > -300, m < 7000 else { return nil }
        return Geo.feet(m)
    }

    /// The ground doesn't move, so a spot's height is kept once it's known.
    private actor Known {
        static let shared = Known()
        private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ground-heights.json")
        private lazy var ft: [String: Double] = (try? JSONDecoder().decode([String: Double].self, from: Data(contentsOf: file))) ?? [:]
        func get(_ k: String) -> Double? { ft[k] }
        func set(_ k: String, _ v: Double) {
            if ft.count > 500 { ft.removeAll() }
            ft[k] = v
            try? JSONEncoder().encode(ft).write(to: file)
        }
    }

    private static func online(_ c: CLLocationCoordinate2D) async -> Double? {
        let key = String(format: "%.5f,%.5f", c.latitude, c.longitude)
        if let v = await Known.shared.get(key) { return v }
        let v = await withTaskGroup(of: Double?.self) { g -> Double? in
            g.addTask { await imageServer(c) }
            g.addTask { await epqs(c) }
            for await v in g { if let v { g.cancelAll(); return v } }
            return nil
        }
        if let v { await Known.shared.set(key, v) }
        return v
    }

    /// 1 m pack (offline, exact) first, then USGS online, then the bundled 5 m grid.
    static func load(_ c: CLLocationCoordinate2D) async -> Result? {
        if let v = await Task.detached(priority: .userInitiated, operation: { Ground1m.ground(c) }).value {
            return Result(navd88Ft: v, source: "USGS 3DEP 1 m lidar, downloaded pack (offline)")
        }
        if let v = await online(c) { return Result(navd88Ft: v, source: "USGS 3DEP, ft NAVD88") }
        if let g = ElevationGrid.covering(c), let s = g.sample(c) {
            return Result(navd88Ft: s.groundNAVD88Ft, source: "USGS 3DEP, \(Int(g.resolutionM)) m \(g.name) grid (offline)")
        }
        return nil
    }
}
