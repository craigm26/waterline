import SwiftUI

/// A cross-section of the street: the ground, the dip it sits in, and the highest tide of the next
/// 30 days against the pipes below. It shows heights, not water on the street now.
struct VerticalSliceCard: View {
    let report: SpotReport

    private var groundFt: Double? { report.groundMLLW ?? report.ground?.navd88Ft }
    private var groundDatum: String { report.groundMLLW != nil ? "ft MLLW" : "ft NAVD88" }
    /// nil where there's no ground grid: an unknown dip isn't a 0 ft dip.
    private var bowlFt: Double? { report.grid?.bowlFt }
    private var peakTideFt: Double? { report.worstWaterMLLW }
    private var tideHeadFt: Double? {
        guard let g = report.groundMLLW, let p = peakTideFt else { return nil }
        return g - p
    }
    private var tideLocked: Bool { (tideHeadFt ?? .infinity) < TideLock.pipeFt }

    private var status: (String, Color) {
        if tideLocked { return ("Tide can block drains ▨", .red) }
        if let b = bowlFt, b >= 1.5 { return (b > 6.5 ? "Deep dip or underpass" : "In a dip", .orange) }
        if tideHeadFt != nil { return ("Above the tide", .teal) }
        return ("Tide not compared", .gray)
    }

    private var caption: String {
        var s = "A sketch, not to scale. Ground is in \(groundDatum). "
        if tideHeadFt != nil {
            s += String(format: "The tide line is the highest in the next 30 days, with the sea's recent anomaly when it runs high. Drains are assumed ▨ to stop emptying when it comes within %.0f ft of the ground. ", TideLock.pipeFt)
        }
        if (bowlFt ?? 0) >= 0.3 { s += "The dashed box is the most water this dip holds before it spills, not water there now." }
        else if bowlFt == nil { s += "The dip depth needs this place's ground data, in Offline data." }
        return s
    }

    var body: some View {
        Card {
            HStack {
                Text("Street and drains, side view").font(.headline)
                Spacer()
                Text(status.0)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(status.1.opacity(0.18), in: Capsule())
                    .foregroundStyle(status.1)
            }

            CrossSectionCanvas(
                groundFt: groundFt,
                bowlFt: bowlFt ?? 0,
                peakTideFt: peakTideFt,
                tideHeadFt: tideHeadFt,
                tideLocked: tideLocked
            )
            .frame(height: 185)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator.opacity(0.4)))

            HStack(spacing: 10) {
                metricPill(title: "Ground ○", value: groundFt.map { String(format: "%.1f ft", $0) } ?? "—", tint: .blue)
                metricPill(title: "Above top tide ○", value: tideHeadFt.map { String(format: "%+.1f ft", $0) } ?? "—", tint: tideLocked ? .red : .teal)
                metricPill(title: "Dip depth ○", value: bowlFt.map { String(format: "%.1f ft", $0) } ?? "—", tint: (bowlFt ?? 0) >= 1.5 ? .orange : .secondary)
            }
            Text(caption).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func metricPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold().monospacedDigit()).foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct CrossSectionCanvas: View {
    let groundFt: Double?
    let bowlFt: Double
    let peakTideFt: Double?
    let tideHeadFt: Double?
    let tideLocked: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let streetY = h * 0.54

            // Sky (over-street) & soil (under-street)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: streetY)), with: .color(Color(red: 0.05, green: 0.11, blue: 0.18)))
            ctx.fill(Path(CGRect(x: 0, y: streetY, width: w, height: h - streetY)), with: .color(Color(red: 0.08, green: 0.11, blue: 0.15)))

            // Building + curb on left
            ctx.fill(Path(CGRect(x: 10, y: streetY - 62, width: 52, height: 62)), with: .color(Color(red: 0.12, green: 0.20, blue: 0.30)))
            ctx.fill(Path(CGRect(x: 62, y: streetY - 8, width: 24, height: 8)), with: .color(Color(red: 0.20, green: 0.29, blue: 0.40)))

            // 5'9" human scale marker
            let px: CGFloat = 74
            ctx.fill(Path(ellipseIn: CGRect(x: px - 4, y: streetY - 40, width: 8, height: 8)), with: .color(.white.opacity(0.85)))
            var bodyPath = Path()
            bodyPath.move(to: CGPoint(x: px, y: streetY - 32))
            bodyPath.addLine(to: CGPoint(x: px, y: streetY - 16))
            bodyPath.move(to: CGPoint(x: px, y: streetY - 16))
            bodyPath.addLine(to: CGPoint(x: px - 4, y: streetY - 8))
            bodyPath.move(to: CGPoint(x: px, y: streetY - 16))
            bodyPath.addLine(to: CGPoint(x: px + 4, y: streetY - 8))
            ctx.stroke(bodyPath, with: .color(.white.opacity(0.85)), lineWidth: 2)

            // How much the dip can hold before it spills: an outline, because no water is computed here
            if bowlFt >= 0.3 {
                let pondH = min(streetY - 22, max(12, CGFloat(bowlFt) * 9))
                let pondRect = CGRect(x: 86, y: streetY - pondH, width: w * 0.48, height: pondH)
                ctx.stroke(Path(pondRect), with: .color(.cyan.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                ctx.draw(Text(String(format: "Holds up to %.1f ft", bowlFt)).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundColor(.cyan), at: CGPoint(x: pondRect.midX, y: pondRect.minY - 7))
            }

            // Street surface line
            var streetLine = Path()
            streetLine.move(to: CGPoint(x: 0, y: streetY))
            streetLine.addLine(to: CGPoint(x: w, y: streetY))
            ctx.stroke(streetLine, with: .color(.white.opacity(0.85)), lineWidth: 2)

            // Storm drain grate + catch basin + under-street outfall pipe
            let pipeColor: Color = tideHeadFt == nil ? .gray : tideLocked ? .red : .teal
            let grateX = w * 0.44
            ctx.fill(Path(CGRect(x: grateX - 12, y: streetY - 2, width: 24, height: 4)), with: .color(.yellow))
            let basin = CGRect(x: grateX - 7, y: streetY + 2, width: 14, height: 36)
            ctx.fill(Path(basin), with: .color(Color(red: 0.11, green: 0.16, blue: 0.24)))
            ctx.stroke(Path(basin), with: .color(pipeColor), lineWidth: 1.8)

            let outfallX = w * 0.74
            let pipe = CGRect(x: grateX + 7, y: streetY + 24, width: outfallX - (grateX + 7), height: 14)
            ctx.fill(Path(pipe), with: .color(Color(red: 0.11, green: 0.16, blue: 0.24)))
            ctx.stroke(Path(pipe), with: .color(pipeColor), lineWidth: 1.8)

            // The tide on the right, only when there's one to compare
            if let head = tideHeadFt {
                let tideY = max(streetY - 30, min(h - 14, streetY + CGFloat(head) * 5))
                let tideRect = CGRect(x: outfallX, y: tideY, width: w - outfallX, height: h - tideY)
                ctx.fill(Path(tideRect), with: .color(pipeColor.opacity(0.32)))
                var tideTop = Path()
                tideTop.move(to: CGPoint(x: outfallX, y: tideY))
                tideTop.addLine(to: CGPoint(x: w, y: tideY))
                ctx.stroke(tideTop, with: .color(pipeColor), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                if let pt = peakTideFt {
                    ctx.draw(Text(String(format: "Tide %.1f ft", pt)).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundColor(pipeColor), at: CGPoint(x: outfallX + (w - outfallX) / 2, y: min(h - 7, tideY + 9)))
                }
            }

            // Crisp annotations
            ctx.draw(Text("STREET").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundColor(.cyan), at: CGPoint(x: 30, y: 12))
            ctx.draw(Text("BELOW STREET").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundColor(.gray), at: CGPoint(x: 49, y: streetY + 14))
            if let g = groundFt {
                ctx.draw(Text(String(format: "Street %.1f ft", g)).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundColor(.white), at: CGPoint(x: w - 54, y: streetY - 10))
            }
        }
    }
}
