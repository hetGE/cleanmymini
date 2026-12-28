import SwiftUI
import CleanCore

/// Free space over the last 8 weeks: a small filled line, a dot where each clean happened.
/// Drawn with paths (no Charts) so it matches the panel's capacity bar and renders in snapshots.
struct TrendChart: View {
    let points: [FreeSpaceSample]
    let from: Date
    let to: Date
    var color: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let layout = Self.layout(points, from: from, to: to, size: size)
            ZStack(alignment: .topLeading) {
                // A faint baseline, so an empty or flat chart still reads as a chart.
                Path { p in
                    p.move(to: CGPoint(x: 0, y: size.height - 0.5))
                    p.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                }
                .stroke(.quaternary, lineWidth: 1)
                if layout.count >= 2 {
                    Path { p in
                        p.move(to: CGPoint(x: layout[0].x, y: size.height))
                        for pt in layout { p.addLine(to: pt) }
                        p.addLine(to: CGPoint(x: layout[layout.count - 1].x, y: size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                    Path { p in
                        p.move(to: layout[0])
                        for pt in layout.dropFirst() { p.addLine(to: pt) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                ForEach(Array(zip(points.indices, layout)).filter { points[$0.0].clean }, id: \.0) { _, pt in
                    Circle()
                        .fill(Color.green)
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1))
                        .frame(width: 6, height: 6)
                        .position(pt)
                }
            }
        }
    }

    /// Where each reading goes: time across, free space up (the lowest reading near the bottom, a
    /// little headroom above the highest).
    static func layout(_ points: [FreeSpaceSample], from: Date, to: Date, size: CGSize) -> [CGPoint] {
        guard !points.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let span = max(1, to.timeIntervalSince(from))
        let values = points.map { Double($0.freeBytes) }
        let lo = values.min()!, hi = values.max()!
        let pad = max((hi - lo) * 0.15, hi * 0.02, 1)
        let bottom = max(0, lo - pad), top = hi + pad
        let inset: CGFloat = 3          // dots stay inside
        return points.map { s in
            let x = CGFloat(s.date.timeIntervalSince(from) / span) * (size.width - 2 * inset) + inset
            let y = size.height - inset - CGFloat((Double(s.freeBytes) - bottom) / (top - bottom)) * (size.height - 2 * inset)
            return CGPoint(x: min(max(x, inset), size.width - inset), y: y)
        }
    }
}

/// The panel's trend box: caption, total freed, the chart.
struct TrendBox: View {
    let state: AppState
    static let chartHeight: CGFloat = 34

    var body: some View {
        let now = max(state.now(), state.trend.last?.date ?? .distantPast)
        let points = TrendRules.chartPoints(state.trend, now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(Texts.trendTitle)
                Spacer(minLength: 6)
                if let total = Texts.totalsCaption(state.totals) {
                    Text(total).foregroundStyle(Color.freedText)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            TrendChart(points: points, from: now.addingTimeInterval(-TrendRules.chartDays * 86_400), to: now)
                .frame(height: Self.chartHeight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        .accessibilityElement(children: .ignore)
        // One label with the total too: a value on this element never reached VoiceOver (0.9).
        .accessibilityLabel([Texts.trendAccessibility(points, now: state.disk?.freeBytes), Texts.totalsLine(state.totals)]
            .compactMap { $0 }.joined(separator: " "))
    }

    /// Shown once there are two readings to draw a line between.
    static func shows(_ state: AppState) -> Bool { state.trend.count >= 2 }
}
