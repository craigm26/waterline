import Foundation
import CoreLocation
import SwiftUI

/// Provenance, per the repo rule: official = solid, derived = outlined, assumed = hatched.
enum Provenance {
    case official, derived, assumed
    var mark: String {
        switch self {
        case .official: return "●"
        case .derived: return "○"
        case .assumed: return "▨"
        }
    }
}

/// One water level to show in AR, relative to the ground at this spot.
struct WaterScenario: Identifiable, Hashable {
    let id: String
    let label: String
    let detail: String
    /// Water depth above the ground here, ft. nil = the water doesn't reach this spot.
    let depthFt: Double?
    let provenance: Provenance
    let isStressTest: Bool
    /// For a scenario that plays out over time: the depth hour by hour.
    var timeline: WaterTimeline?
    /// For a scenario built up in layers (a king tide, then El Niño, then a storm...): each layer's
    /// running total, so the camera can raise the water one layer at a time.
    var stages: [Stage] = []
    struct Stage: Hashable { let label: String; let detail: String; let depthFt: Double?; let levelFt: Double; let prov: Provenance }
}

/// Everything Waterline knows about one spot. Built by `SpotReport.build(at:)`.
struct SpotReport {
    /// `unknown` = nothing found, but a source that could have raised the risk didn't answer.
    enum Level {
        case low, watch, high, unknown
        var word: String {
            switch self {
            case .high: return "High"
            case .watch: return "Watch"
            case .low: return "Low"
            case .unknown: return "Incomplete"
            }
        }
        var tint: Color {
            switch self {
            case .high: return .red
            case .watch: return .orange
            case .low: return .green
            case .unknown: return .gray
            }
        }
    }

    let coordinate: CLLocationCoordinate2D
    var placeLabel: String?
    var ground: GroundElevation.Result?
    var grid: ElevationGrid.Sample?
    var nearbyBowl: ElevationGrid.GridSpot?
    var tide: TideOutlook?
    var rain: RainOutlook?
    var rainEstimate: RainEstimate?
    /// The NWS station whose rain gauge supplied the last 6 hours.
    var rainStation: String?
    /// NOAA Atlas 14 storm depths at this spot.
    var frequency: RainFrequency?
    /// NOAA sea level rise scenarios at the tide station.
    var slr: SeaLevelRise?
    var coast: CoastStack?
    var floodDays: FloodDaysOutlook?
    var enso: ENSO?
    /// USGS, state and local water sensors near the spot (no flood stages; context only).
    var sensors: [Sensor] = []
    /// California DWR's Best Available Maps and levee flood protection zone (California only).
    var caMaps: CAFloodplains?
    /// NOAA NHC surge bands by hurricane category (Atlantic and Gulf).
    var surge: SurgeHazard?
    var drains: [(Places.Drain, Double)] = []
    var flood311Near = 0        // within 150 m (~500 ft)
    var lowSpot: (Places.LowSpot, Double)?
    /// Nearest dry ground for this month's highest tide + anomaly + the record storm push (SF grid).
    var higherGround: ElevationGrid.GridSpot?
    var inZone = false
    var inSF = false
    /// Live official NWS active alerts at this coordinate (api.weather.gov).
    var alerts: [NWSAlert] = []
    /// Bundled Los Angeles flood intelligence when this spot is inside LA County / Greater Basin.
    var laIntel: LAFloodIntel.Summary?
    var inLA: Bool { laIntel != nil }
    /// This place's layers (bundled, pack or live), and the tags built from them.
    var layers: Places?
    var layerPOIs: [POI] = []
    var pois: [POI] = []
    /// River gauges within 60 km (NWS), nearest first; the AR view tags them.
    var gauges: [RiverGauge] = []
    /// The nearest gauge within 15 km whose flood stages convert to elevations.
    var river: RiverFloodLevels?
    var fema: FEMAZone?
    /// The highest crest NOAA lists for the river gauge in its current datum, as ft NAVD88.
    var riverRecord: (navd88: Double, time: Date, olderHigher: [Date])?
    /// NOAA's forecast peak in the next 3 days at the nearest forecast gauge (within 15 km).
    var riverForecast: RiverForecast?
    /// Its flood stages, for comparing the forecast.
    var forecastStages: GaugeDetail?
    var gridName: String?
    var problems: [String] = []
    /// When these readings were taken.
    var builtAt = Date()
    /// Sources that feed the risk level and didn't answer. A risk of "low" needs this to be empty.
    var unanswered: [String] = []

    // MARK: derived numbers

    /// Only SF's 311 feed is flooding reports. Other cities' feeds mostly log drain service
    /// requests, so they're shown but don't move the risk level.
    var floodReports: Int { inSF ? flood311Near : 0 }

    /// ft MLLW = ft NAVD88 + k. From the station's own datums; the SF value offline.
    var navdToMLLW: Double? { tide?.navd88ToMLLW ?? (inSF ? -0.06 : nil) }
    var groundMLLW: Double? { guard let g = ground, let k = navdToMLLW else { return nil }; return g.navd88Ft + k }
    var bowlFt: Double { grid?.bowlFt ?? 0 }
    /// The lowest Bay level that reaches this spot overland (SF grid); elsewhere we can only assume
    /// an open connection, which is the bathtub assumption and is labelled as such.
    var bayReachesMLLW: Double? { groundMLLW.map { $0 + bowlFt } }
    var connectivityKnown: Bool { grid != nil }
    var anomaly: Double { max(tide?.anomalyFt ?? 0, 0) }
    var worstWaterMLLW: Double? { tide?.highest.map { $0.ft + anomaly } }
    var coastalMarginFt: Double? {
        guard let b = bayReachesMLLW, let w = worstWaterMLLW else { return nil }
        return b - w
    }
    var rain72: Double { rain?.next72In ?? 0 }
    /// How far the river at major flood stage would stand above this ground (NAVD88 both sides).
    var riverMajorAboveGroundFt: Double? {
        guard let rv = river, let g = ground?.navd88Ft else { return nil }
        return rv.majorNAVD88 - g
    }

    var level: Level {
        let m = coastalMarginFt ?? .infinity
        let riverNow = gauges.first.map { $0.severity >= 2 && Geo.distance(coordinate, $0.coordinate) < 15_000 } ?? false
        let severeNWS = alerts.contains(where: { $0.isSevereFloodWarning })
        let floodNWS = alerts.contains(where: { $0.isFloodRelated })
        if m < 1 || (bowlFt >= 1 && (inZone || floodReports >= 10)) || riverNow || severeNWS || ["V", "VE"].contains(fema?.zone ?? "") { return .high }
        if m < 3 || bowlFt >= 0.5 || inZone || floodReports >= 5 || (nearbyBowl?.valueFt ?? 0) >= 1.5
            || floodNWS || (fema?.inSFHA ?? false) || !(caMaps?.in100.isEmpty ?? true) || !(caMaps?.in200.isEmpty ?? true) || (riverMajorAboveGroundFt ?? -1) > 0 || (fema?.subtype ?? "").uppercased().contains("LEVEE") { return .watch }
        return unanswered.isEmpty ? .low : .unknown
    }

    var title: String {
        switch level {
        case .high: return "Higher flood risk here"
        case .watch: return "Some flood risk here"
        case .low: return "Low flood risk here"
        case .unknown: return "Can't give a full answer here"
        }
    }

    // MARK: words

    /// One line per hazard, most important first. Lines that say a hazard doesn't reach here go
    /// last, so the first few lines a person reads are the ones that matter at this spot.
    var findings: [String] {
        var out: [String] = [], calm: Set<String> = []
        func quiet(_ line: String) { out.append(line); calm.insert(line) }
        if let top = alerts.first {
            let extra = alerts.count > 1 ? " (+\(alerts.count - 1) more active NWS alert\(alerts.count == 2 ? "" : "s"))" : ""
            let until = top.expiresLabel.map { " · \($0)" } ?? ""
            out.append("Live NWS alert ●: \(top.event) (\(top.severity))\(until)\(extra).")
        }
        if let scar = laIntel?.nearestScars.first, scar.miles <= 8 {
            out.append(String(format: "Near %@ (%.1f mi ○, %@ · %@): post-fire debris flows can trigger near 0.50 in/hr on fresh scars and 0.75+ in/hr on 1–2 yr scars ●.",
                              scar.scar.name, scar.miles, scar.scar.fire_date, scar.scar.formattedAcres))
        }
        if let m = coastalMarginFt, let w = worstWaterMLLW, let top = tide?.highest {
            let when = Self.day.string(from: top.time)
            if m < 0 {
                out.append(String(format: "The highest tide this month (%@, %.1f ft with today's anomaly) would reach this spot%@.",
                                  when, w, connectivityKnown ? " overland" : ""))
            } else if m < 1 {
                out.append(String(format: "Within a foot of the highest tide this month (%@).", when))
            } else if m < 6 {
                if let r = coast?.record, let push = r.pushFt, push > 0.1 {
                    out.append(String(format: "%.1f ft above the highest tide this month (%@). The %d storm, %@'s record, pushed the sea %.1f ft above the tide.", m, when, r.year, tide?.stationName ?? "the station", push))
                } else {
                    out.append(String(format: "%.1f ft above the highest tide this month (%@). A strong storm surge adds about 2 ft (assumed).", m, when))
                }
            } else {
                quiet(String(format: "%.0f ft above the highest tide this month: the Bay isn't a risk here.", m))
            }
            if connectivityKnown, bowlFt >= 0.5, let g = groundMLLW, w > g {
                out.append(String(format: "Your ground is below that tide, but higher ground around you keeps the Bay out until it reaches %.1f ft.", g + bowlFt))
            }
        } else if tide == nil, ground != nil, !unanswered.contains(Self.tideSource) {
            out.append("No tide gauge within 60 km, so coastal flooding isn't assessed here.")
        }
        if let t = tide, ground != nil, groundMLLW == nil {
            out.append("NOAA lists no height tie (NAVD88) for the tide station at \(t.stationName), so its tides can't be compared with the ground here.")
        }
        if let rise = slr?.ft(by: 2050), let m = coastalMarginFt {
            let left = m - rise
            (left > 3 ? quiet : { out.append($0) })(String(format: "NOAA's intermediate scenario adds %.1f ft of sea level by 2050 at %@. This month's highest tide would then %@.",
                              rise, tide?.stationName ?? "the station",
                              left < 0 ? "reach this spot" : String(format: "stay %.1f ft below it", left)))
        }
        if let t = tide, let c = coast, let now = c.monthNow, let m = coastalMarginFt {
            let enso = self.enso
            var line: String
            if c.pacific, let e = enso, e.isElNino {
                line = String(format: "NOAA's El Niño index is +%.2f (%@): %@", e.index, e.season, e.phase)
                if let a = e.aheadLine { line += ", and NOAA gives a \(a)" }
                line += String(format: ". The sea at %@ ran %+.1f ft above normal in %@", t.stationName, now.ft, now.label)
            } else {
                line = String(format: "The sea at %@ ran %+.1f ft against normal in %@", t.stationName, now.ft, now.label)
            }
            if let top = c.elNinoTop, top.ft > 0.3 {
                line += String(format: ". Its highest month since %@ was %@ (%+.1f ft)", c.firstYearLabel, top.label, top.ft)
            }
            if let k = c.king { line += String(format: ". This year's king tide, %@ at %.1f ft, would arrive on top of whatever the sea is doing then.", Self.day.string(from: k.time), k.ft) } else { line += "." }
            (m > 6 ? quiet : { out.append($0) })(line)
        }
        if let rv = river, let d = riverMajorAboveGroundFt {
            let name = rv.gauge.name
            if d > 0 {
                out.append(String(format: "At major flood stage, the %@ stands %.1f ft (NAVD88) at the gauge %.0f km away: %.1f ft above the ground here. Levees and banks keep it out; if one failed nearby, water could approach that depth. The river surface rises upstream, so treat this as a floor.", name, rv.majorNAVD88, rv.km, d))
            } else {
                quiet(String(format: "You're %.1f ft above the %@ at major flood stage, measured at the gauge %.0f km away (the river runs higher upstream).", -d, name, rv.km))
            }
        }
        if let g = gauges.first(where: { $0.severity >= 1 }) {
            // A flooding gauge leads only when it's close; farther off it's context, with its distance.
            let km = Geo.distance(coordinate, g.coordinate) / 1000
            (km < 15 ? { out.append($0) } : quiet)(String(format: "%@, %.0f mi away, is at %@ now (%@).", g.name, max(1, km / 1.609), g.categoryLabel.lowercased(), g.observed.map { String(format: "%.1f ft", $0) } ?? "no reading"))
        }
        if let f = fema { (f.zone.hasPrefix("X") ? quiet : { out.append($0) })("FEMA \(f.plain).") }
        if let m = caMaps, !m.isEmpty { out.append(m.plain) }
        if let s = surge?.plain { out.append(s) }
        if bowlFt >= 0.5 {
            out.append(String(format: "This spot sits %.1f ft below the lowest rim around it%@: rain collects here before it can drain away, and a flood that tops the rim fills it.", bowlFt, gridName.map { " (\($0) lidar)" } ?? ""))
        } else if let b = nearbyBowl, b.valueFt >= 0.5 {
            out.append(String(format: "There's a %.1f ft deep bowl %@ to the %@.", b.valueFt, Geo.walk(b.metres),
                              Geo.compass(from: coordinate, to: b.coordinate)))
        }
        if let ls = lowSpot, ls.1 < 250 {
            out.append(inSF ? "You're at one of the city's 50 worst street low spots: \(ls.0.name) (#\(ls.0.rank))."
                             : "You're near a mapped low spot in the ground: \(ls.0.name). This comes from elevation, not flood records.")
        }
        if inZone, inSF { out.append("Inside SFPUC's 100-year storm flood zone.") }
        if flood311Near > 0 {
            out.append(inSF ? "\(flood311Near) flooding report\(flood311Near == 1 ? "" : "s") to 311 within 500 ft."
                            : "\(layers?.reportsLabel ?? "City requests") within 500 ft: \(flood311Near).")
        }
        if let f = frequency, let h = f.hour100, let d = f.day100 {
            var line = String(format: "NOAA Atlas 14: a 100-year storm here drops %.1f in in its heaviest hour and %.1f in over 24 h.", h, d)
            if let e = rainEstimate?.year100 {
                line += e.ft >= 0.05 ? String(format: " Waterline estimates %.1f ft standing here from that hour, drains working.", e.ft)
                                      : " Waterline estimates no standing water here from that hour, drains working."
            }
            out.append(line)
        }
        if let r = rain {
            if r.next72In >= 0.05 {
                out.append(String(format: "NWS forecast: %.2f in of rain in the next 3 days (%d%% chance in the next 24 h).", r.next72In, r.chance24Pct))
            } else { quiet("NWS forecast: no meaningful rain in the next 3 days.") }
        }
        if !unanswered.isEmpty {
            out.insert("Couldn't check: \(unanswered.joined(separator: ", ")). " + (level == .unknown
                       ? "Nothing else here points to a flood, but that isn't the same as low risk."
                       : "The risk could be higher than shown."), at: level == .unknown || alerts.isEmpty ? 0 : 1)
        }
        return out.filter { !calm.contains($0) } + out.filter { calm.contains($0) }
    }

    /// Things a person here can actually do.
    var actions: [String] {
        var out: [String] = []
        if let near = drains.first(where: { !$0.0.deep_pit }), near.1 < 200 {
            let (d, m) = near
            let lead = rain72 >= 0.25 ? "Before the rain, check" : "Know"
            out.append("\(lead) the storm drain \(Geo.walk(m)) \(Geo.compass(from: coordinate, to: d.coordinate))\(d.ranked ? " (#\(d.rank) of 23,835 in the city)" : ""). If leaves cover the grate and it's safe, clear them; report blockages to 311.")
        }
        if let pit = drains.first(where: { $0.0.deep_pit }), pit.1 < 200 {
            let (d, m) = pit
            out.append("The drain \(Geo.walk(m)) \(Geo.compass(from: coordinate, to: d.coordinate)) sits in a deep pit (underpass or stairwell). Don't climb in; report it to 311.")
        }
        if bowlFt >= 1 || (lowSpot?.1 ?? .infinity) < 250 { out.append("Don't park or store anything at the low point during heavy rain.") }
        if let hg = higherGround {
            out.append("Higher ground (dry above this month's highest water and a major river flood): \(Geo.walk(hg.metres)) \(Geo.compass(from: coordinate, to: hg.coordinate)). The arrow on the Water line tab points to it.")
        }
        if let m = coastalMarginFt, m < 2, let top = tide?.highest {
            out.append("Check the tide before walking or parking here around \(Self.day.string(from: top.time)).")
        }
        if inLA {
            if let scar = laIntel?.nearestScars.first, scar.miles <= 10 {
                out.append("Near \(scar.scar.name): obey official evacuation orders immediately; intense rain (0.50+ in/hr on fresh scars, 0.75+ in/hr on 1–2 yr scars) can trigger rapid mud and boulder flows.")
            }
            out.append("LA emergency alerts & evacuations: sign up for Alert LA County (alert.lacounty.gov) and City of LA NotifyLA (emergency.lacity.gov), and check live evacuation zones on Genasys Protect (protect.genasys.com).")
            out.append("Storm hub, roads & shelters: check Ready LA County (ready.lacounty.gov), Caltrans District 7 QuickMap (quickmap.dot.ca.gov), and dial 211 (211la.org) for storm assistance or shelters.")
            out.append("Official LA forecasts & warnings: NWS Los Angeles/Oxnard (weather.gov/lox).")
        } else {
            out.append(inSF ? "Official alerts: text your ZIP code to 888-777 (AlertSF)." : "Official warnings come from your local National Weather Service office.")
        }
        return out
    }

    /// Water levels to see in AR, as depth above the ground here.
    var scenarios: [WaterScenario] {
        var out: [WaterScenario] = []
        if let e = rainEstimate {
            func d(_ ft: Double) -> Double? { ft >= 0.05 ? ft : nil }
            if let w = e.water {
                let peak = w.peak
                out.append(.init(id: "forecast", label: "Now through the next 3 days",
                                 detail: String(format: "%.2f in measured in the last 6 h, %.2f in forecast · Waterline estimate, drains working. Press play to watch it.", w.measuredIn, w.forecastIn),
                                 depthFt: peak.map(\.ft), provenance: .derived, isStressTest: false, timeline: w))
            }
            let rain = String(format: "%.2f in forecast", e.forecastIn)
            out.append(.init(id: "rain-work", label: "Next 24 h rain, drains working", detail: "\(rain) · Waterline estimate, drains assumed to take 0.5 in/h",
                             depthFt: d(e.workingFt), provenance: .derived, isStressTest: false))
            out.append(.init(id: "rain-block", label: "Next 24 h rain, drains blocked", detail: "\(rain) · Waterline estimate",
                             depthFt: d(e.blockedFt), provenance: .assumed, isStressTest: false))
            if let y = e.year10 {
                out.append(.init(id: "rain-10", label: "10-year storm, heaviest hour", detail: String(format: "%.2f in, NOAA Atlas 14 · Waterline estimate, drains working", y.inches),
                                 depthFt: d(y.ft), provenance: .derived, isStressTest: false))
            }
            if let y = e.day100 {
                out.append(.init(id: "rain-day100", label: "100-year storm, 24 hours", detail: String(format: "%.1f in, NOAA Atlas 14 · Waterline estimate, drains working", y.inches),
                                 depthFt: e.waterDay100.map { $0.peak?.ft } ?? d(y.ft), provenance: .derived, isStressTest: false, timeline: e.waterDay100))
            }
            if let k = e.waterDay100King, k.lockedHours > 0 {
                out.append(.init(id: "rain-day100-king", label: "100-year storm on the king tide",
                                 detail: String(format: "NOAA Atlas 14's 100-year day with its heaviest hour on this year's king tide. Drains here can't empty for %d hours (assumed ▨: tide within %.0f ft of the ground). A what-if, not a forecast.", k.lockedHours, TideLock.pipeFt),
                                 depthFt: k.peak?.ft, provenance: .assumed, isStressTest: true, timeline: k))
            }
            for (i, m) in e.megastorms.enumerated() {
                out.append(.init(id: "mega-\(i)", label: m.whatIf ?? "Megastorm", detail: (m.detail ?? "") + " Waterline estimate, drains working.",
                                 depthFt: m.peak?.ft, provenance: .assumed, isStressTest: true, timeline: m))
            }
            if let y = e.day1000 {
                out.append(.init(id: "rain-day1000", label: "Monster storm: 1000-year, 24 hours", detail: String(format: "%.1f in, NOAA Atlas 14 · Waterline estimate, drains working. A what-if, not a forecast.", y.inches),
                                 depthFt: e.waterDay1000.map { $0.peak?.ft } ?? d(y.ft), provenance: .assumed, isStressTest: true, timeline: e.waterDay1000))
            }
            if let y = e.year100 {
                out.append(.init(id: "rain-100", label: "100-year storm, heaviest hour", detail: String(format: "%.2f in, NOAA Atlas 14 · Waterline estimate, drains working", y.inches),
                                 depthFt: d(y.ft), provenance: .derived, isStressTest: false))
            }
            out.append(.init(id: "rain-stress", label: "2 in in an hour, drains blocked", detail: "Waterline estimate",
                             depthFt: d(e.stressFt), provenance: .assumed, isStressTest: true))
        }
        if bowlFt >= 0.3 {
            out.append(.init(id: "bowl", label: "Rain fills the bowl", detail: String(format: "%.1f ft before it spills (lidar)", bowlFt),
                             depthFt: bowlFt, provenance: .derived, isStressTest: false))
        }
        if let rv = river, let gNAVD = ground?.navd88Ft {
            if let now = rv.observedNAVD88, now > gNAVD {
                out.append(.init(id: "river-now", label: "River now", detail: rv.gauge.name, depthFt: now - gNAVD, provenance: .official, isStressTest: false))
            }
            out.append(.init(id: "river-major", label: "River at major flood stage", detail: "If a levee failed nearby · \(rv.gauge.name)",
                             depthFt: rv.majorNAVD88 > gNAVD ? rv.majorNAVD88 - gNAVD : nil, provenance: .assumed, isStressTest: false))
            if let rec = riverRecord {
                let y = Calendar.current.component(.year, from: rec.time)
                let older = rec.olderHigher.map { String(Calendar.current.component(.year, from: $0)) }
                let label = older.isEmpty ? "River at its record crest (\(y))" : "River at its \(y) crest"
                let note = older.isEmpty ? "" : " Floods in \(older.joined(separator: ", ")) crested higher, but NOAA lists them in an older datum."
                out.append(.init(id: "river-record", label: label, detail: String(format: "%.1f ft NAVD88 at %@, if a levee failed nearby. A what-if, not a forecast.", rec.navd88, rv.gauge.name) + note,
                                 depthFt: rec.navd88 > gNAVD ? rec.navd88 - gNAVD : nil, provenance: .assumed, isStressTest: true))
            }
        }
        if let s = surge {
            // NHC gives bands, so the water shown is the least depth the band promises.
            var shown = Set<Double>()
            for (i, b) in s.bands.enumerated() where [0, 2, 4].contains(i) {
                guard let ft = b.atLeastFt, !shown.contains(ft) else { continue }
                shown.insert(ft)
                out.append(.init(id: "surge-\(i + 1)", label: "Category \(i + 1) hurricane surge", detail: "At least \(Int(ft)) ft (\(b.words)), NOAA NHC worst case at high tide",
                                 depthFt: ft, provenance: .official, isStressTest: false))
            }
        }
        guard let t = tide, let g = groundMLLW, let reach = bayReachesMLLW else { return out }
        func depth(_ level: Double) -> Double? { level >= reach ? level - g : nil }
        if let n = t.nextHigh {
            out.append(.init(id: "next", label: "Next high tide", detail: "\(Self.day.string(from: n.time)), NOAA \(t.stationName)",
                             depthFt: depth(n.ft), provenance: .official, isStressTest: false))
        }
        if let h = t.highest {
            out.append(.init(id: "top", label: "Highest tide this month", detail: Self.day.string(from: h.time),
                             depthFt: depth(h.ft), provenance: .official, isStressTest: false))
            if anomaly > 0.05 {
                out.append(.init(id: "top+a", label: "Highest + today's anomaly", detail: String(format: "+%.2f ft gauge anomaly, if it holds", anomaly),
                                 depthFt: depth(h.ft + anomaly), provenance: .derived, isStressTest: false))
            }
            if let st = coastStages(depth), st.count >= 2 {
                out.append(.init(id: "coast-stack", label: "Coast: tide, El Niño, storm, sea level rise",
                                 detail: "Each layer from its own NOAA source, stacked. A what-if: they rarely all arrive at once, but in Jan 1983 most of them did at San Francisco.",
                                 depthFt: st.last?.depthFt, provenance: .assumed, isStressTest: true, stages: st))
            }
            for y in [2050, 2100] {
                guard let rise = slr?.ft(by: y) else { continue }
                out.append(.init(id: "slr-\(y)", label: "Highest tide this month, with \(y) sea level",
                                 detail: String(format: "+%.1f ft, NOAA intermediate scenario", rise),
                                 depthFt: depth(h.ft + rise), provenance: .derived, isStressTest: false))
            }
        }
        return out
    }

    /// The coastal layers with the depth each would leave here.
    var coastLayers: [WaterScenario.Stage]? {
        guard let g = groundMLLW, let reach = bayReachesMLLW else { return nil }
        return coastStages { $0 >= reach ? $0 - g : nil }
    }

    /// The coastal layers, in the order they stack, each a running total in ft MLLW at the station.
    func coastStages(_ depth: (Double) -> Double?) -> [WaterScenario.Stage]? {
        guard let t = tide else { return nil }
        let base = coast?.king ?? t.highest
        guard let b = base else { return nil }
        var out: [WaterScenario.Stage] = []
        var level = b.ft
        out.append(.init(label: coast?.king != nil ? "King tide" : "Highest tide this month",
                         detail: "\(Self.day.string(from: b.time)), NOAA prediction at \(t.stationName)", depthFt: depth(level), levelFt: level, prov: .official))
        if anomaly > 0.05 {
            level += anomaly
            let why = (enso?.isElNino ?? false) && (coast?.pacific ?? false) ? ", the El Niño sea" : ""
            out.append(.init(label: String(format: "+ the sea running high, +%.1f ft", anomaly),
                             detail: "Measured above prediction at \(t.stationName) over 30 days\(why)", depthFt: depth(level), levelFt: level, prov: .derived))
        }
        if let r = coast?.record, let push = r.pushFt, push > 0.1 {
            level += push
            out.append(.init(label: String(format: "+ the %d storm, +%.1f ft", r.year, push),
                             detail: String(format: "The storm push in %@'s record high water (%.1f ft, %d), tide and sea anomaly taken out", t.stationName, r.ftMLLW, r.year),
                             depthFt: depth(level), levelFt: level, prov: .derived))
        }
        let now = level
        for y in [2050, 2100] {
            guard let rise = slr?.ft(by: y) else { continue }
            out.append(.init(label: String(format: "+ sea level rise by %d, +%.1f ft", y, rise),
                             detail: "NOAA 2022 intermediate scenario at \(t.stationName)", depthFt: depth(now + rise), levelFt: now + rise, prov: .official))
        }
        return out
    }

    /// Times are shown on the phone's clock.
    static let day: DateFormatter = { let d = DateFormatter(); d.dateFormat = "EEE MMM d, h:mm a"; return d }()

    /// The next 72 hours at this spot, one row per source.
    struct Outlook {
        struct Line { let label: String; let value: String; let prov: Provenance; let note: String }
        var rows: [Line] = []
        var reaches = false
        var headline = ""
    }

    var next72: Outlook {
        var o = Outlook()
        var hits: [String] = []
        if let r = rain {
            o.rows.append(.init(label: "Rain", value: String(format: "%.2f in", r.next72In), prov: .official,
                                note: "NWS forecast for the next 3 days, \(r.chance24Pct)% chance in the next 24 h"))
        }
        if let e = rainEstimate {
            if let top = e.water?.peak {
                o.rows.append(.init(label: "Rain water here", value: String(format: "%.1f ft", top.ft), prov: .derived,
                                    note: "Waterline estimate at its deepest, \(Self.day.string(from: top.date)), drains working"))
                if top.ft >= 0.25 { hits.append(String(format: "rain could stand %.1f ft deep here", top.ft)) }
            } else {
                o.rows.append(.init(label: "Rain water here", value: "None", prov: .derived, note: "Waterline estimate from the forecast, drains working"))
            }
        }
        if let f = riverForecast {
            var value = String(format: "%.1f ft", f.peak)
            var note = "\(f.gauge.name) peaks \(Self.day.string(from: f.peakTime)) (NOAA forecast)"
            if let s = forecastStages {
                let stages: [(String, Double?)] = [("major", s.major), ("moderate", s.moderate), ("minor", s.minor), ("action", s.action)]
                if let hit = stages.first(where: { $0.1.map { f.peak >= $0 } ?? false }) {
                    value += " · \(hit.0)"
                    hits.append("\(f.gauge.name) reaches \(hit.0) flood stage")
                } else if let m = s.minor {
                    note += String(format: ", %.1f ft below minor flood stage", m - f.peak)
                }
            }
            if let rv = river, rv.gauge.id == f.gauge.id, let g = ground?.navd88Ft {
                let d = f.peak + rv.datum - g
                note += String(format: d > 0 ? ". That's %.1f ft above your ground, held back by levees and banks" : ". That's %.1f ft below your ground", abs(d))
            }
            o.rows.append(.init(label: "River", value: value, prov: .official, note: note))
        }
        if let t = tide, let reach = bayReachesMLLW {
            let soon = t.highs.filter { $0.time < Date().addingTimeInterval(72 * 3600) }
            if let h = soon.max(by: { $0.ft < $1.ft }) {
                let level = h.ft + anomaly, m = reach - level
                o.rows.append(.init(label: "Highest tide", value: String(format: "%.1f ft", level), prov: anomaly > 0.05 ? .derived : .official,
                                    note: "\(Self.day.string(from: h.time)), \(t.stationName)" + (anomaly > 0.05 ? String(format: ", with today's +%.2f ft anomaly", anomaly) : "")
                                        + (m < 0 ? String(format: ". It would reach this spot, %.1f ft deep", -m) : String(format: ". It stays %.1f ft below this spot", m))))
                if m < 0 { hits.append("the tide reaches this spot") }
            }
        }
        o.reaches = !hits.isEmpty
        // Say "nothing reaches this spot" only when the forecasts behind it arrived.
        let gaps = unanswered.filter { [Self.rainSource, Self.tideSource, Self.riverSource, Self.groundSource].contains($0) }
        o.headline = hits.isEmpty ? (gaps.isEmpty ? "Nothing in the forecast reaches this spot."
                                                  : "Nothing found so far, but these didn't answer: \(gaps.joined(separator: ", ")).") : hits.joined(separator: "; ").prefix(1).uppercased() + hits.joined(separator: "; ").dropFirst() + "."
        if o.rows.isEmpty { o.headline = "No forecasts answered for this spot." }
        return o
    }

    // MARK: building

    static let tideSource = "NOAA tides", rainSource = "NWS rain forecast", riverSource = "NWS river gauges"
    static let alertSource = "NWS alerts", femaSource = "FEMA flood zone", groundSource = "ground height"

    /// A source's answer, and whether it answered at all.
    private static func ask<T>(_ load: @escaping () async throws -> T?) async -> (value: T?, answered: Bool) {
        do { return (try await load(), true) } catch { return (nil, false) }
    }

    static func build(at c: CLLocationCoordinate2D) async -> SpotReport {
        var r = SpotReport(coordinate: c)
        r.inSF = Places.inSF(c)
        r.laIntel = LAFloodIntel.summary(at: c)
        async let alerts = ask { try await NWSAlerts.load(at: c) }
        async let ground = GroundElevation.load(c)
        async let tide = ask { try await TideOutlook.load(near: c) }
        async let rain = try? RainOutlook.load(c)
        async let label = placeName(c)
        async let gauges = ask { try await RiverGauge.near(c) }
        async let fema = ask { try await FEMAZone.load(c) }
        async let frequency = RainFrequency.load(c)
        async let caMaps = CAFloodplains.load(c)
        async let surge = SurgeHazard.load(c)
        await LiveLayers.prepare(near: c)
        // the grids and city layers are local but heavy on first load: keep them off the main actor
        let local = await Task.detached(priority: .userInitiated) { () -> (ElevationGrid.Sample?, ElevationGrid.GridSpot?, String?, [(Places.Drain, Double)], Int, (Places.LowSpot, Double)?, Bool, Places?, [POI]) in
            let g = ElevationGrid.covering(c)
            guard let p = Places.covering(c) else { return (g?.sample(c), g?.deepestBowl(near: c), g?.name, [], 0, nil, false, nil, []) }
            return (g?.sample(c), g?.deepestBowl(near: c), g?.name, p.drains(near: c, within: 400, limit: 3),
                    p.flood311Count(near: c, within: 150), p.nearestLowSpot(to: c, within: 600), p.inFloodZone(c), p, SpotReport.layerPOIs(p, at: c))
        }.value
        (r.grid, r.nearbyBowl, r.gridName, r.drains, r.flood311Near, r.lowSpot, r.inZone, r.layers, r.layerPOIs) = local
        r.ground = await ground
        let tideAnswer = await tide
        r.tide = tideAnswer.value
        r.rain = await rain
        r.frequency = await frequency
        if let hours = r.rain?.hourlyNext24In {
            let f = r.frequency
            let h72 = r.rain?.hourlyNext72In ?? []
            let obs = await RainSeries.observed(r.rain?.observationStations)
            r.rainStation = obs?.station
            let past = obs?.hoursAgo ?? []
            // Drains near the shore can't empty on a high tide: the hourly tide for the forecast,
            // and for the day around this year's king tide.
            var lock: TideLock?, kingLock: TideLock?
            if let t = r.tide, let g = r.groundMLLW {
                let now = Date()
                async let hourly = HourlyTide.load(t.stationID, from: now.addingTimeInterval(-6 * 3600), hours: 80)
                async let king = CoastStack.kingTide(t.stationID)
                lock = TideLock(groundMLLW: g, anomalyFt: r.anomaly, tide: await hourly)
                if let k = await king {
                    let kt = await HourlyTide.load(t.stationID, from: k.time.addingTimeInterval(-14 * 3600), hours: 52)
                    let stormPeak = (Calendar.current.dateInterval(of: .hour, for: now)?.start ?? now).addingTimeInterval(12 * 3600)
                    kingLock = TideLock(groundMLLW: g, anomalyFt: r.anomaly, tide: kt, shift: k.time.timeIntervalSince(stormPeak))
                }
            }
            let l = lock, kl = kingLock
            r.rainEstimate = await Task.detached(priority: .userInitiated) { RainEstimate.make(c, forecast: hours, forecast72: h72, observed: past, frequency: f, lock: l, kingLock: kl) }.value
        }
        r.placeLabel = await label
        let alertAnswer = await alerts, gaugeAnswer = await gauges, femaAnswer = await fema
        r.alerts = alertAnswer.value ?? []
        r.gauges = gaugeAnswer.value ?? []
        r.fema = femaAnswer.value
        r.unanswered = [(Self.alertSource, alertAnswer.answered), (Self.rainSource, r.rain != nil), (Self.groundSource, r.ground != nil),
                        (Self.tideSource, tideAnswer.answered), (Self.riverSource, gaugeAnswer.answered), (Self.femaSource, femaAnswer.answered)]
            .filter { !$0.1 }.map(\.0)
        r.caMaps = await caMaps
        r.surge = await surge
        let gaugeList = r.gauges, stationID = r.tide?.stationID
        async let sensors = Sensor.near(c, skipping: gaugeList)
        async let slr: SeaLevelRise? = stationID == nil ? nil : SeaLevelRise.load(station: stationID!)
        let tideNow = r.tide
        async let coast: CoastStack? = tideNow == nil ? nil : CoastStack.load(tideNow!)
        async let enso = ENSO.load()
        async let floodDays: FloodDaysOutlook? = tideNow == nil ? nil : FloodDaysOutlook.load(tideNow!.stationID)
        r.river = await RiverFloodLevels.load(r.gauges, near: c)
        if let rv = r.river, let d = await GaugeDetail.load(rv.gauge.id), let top = d.topCrest {
            r.riverRecord = (top.stage + rv.datum, top.time, d.olderHigher)
        }
        for g in r.gauges.prefix(4) where Geo.distance(c, g.coordinate) < 15_000 {
            if let f = await RiverForecast.load(g) {
                r.riverForecast = f
                r.forecastStages = await GaugeDetail.load(g.id)
                break
            }
        }
        r.sensors = await sensors
        r.slr = await slr
        r.coast = await coast
        r.enso = await enso
        r.floodDays = await floodDays
        // Higher ground: dry for this month's highest tide + anomaly + the station's record storm
        // push (2 ft where there's no record), and above the
        // nearby river at major flood stage, whichever is higher.
        var needNAVD: Double?
        if let m = r.coastalMarginFt, m < 3, let w = r.worstWaterMLLW, let k = r.navdToMLLW { needNAVD = w + (r.coast?.record?.pushFt ?? 2) - k }
        if let rv = r.river, (r.riverMajorAboveGroundFt ?? -1) > 0 { needNAVD = max(needNAVD ?? -.infinity, rv.majorNAVD88 + 1) }
        if let need = needNAVD, let g = r.ground?.navd88Ft, g < need {
            r.higherGround = await Task.detached(priority: .userInitiated) {
                ElevationGrid.covering(c)?.higherGround(near: c, aboveNAVD88Ft: need, maxM: 3000)
            }.value
        }
        if r.ground == nil { r.problems.append("Ground elevation unavailable (no network, and no offline grid here: download this region's pack).") }
        r.pois = r.makePOIs()
        return r
    }

    private static func placeName(_ c: CLLocationCoordinate2D) async -> String? {
        let p = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first
        guard let p else { return nil }
        return [p.name, p.subLocality ?? p.locality].compactMap { $0 }.joined(separator: ", ")
    }
}
