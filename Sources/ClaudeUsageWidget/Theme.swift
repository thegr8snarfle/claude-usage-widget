import SwiftUI
import AppKit

extension UsageSeverity {
    var color: Color {
        switch self {
        case .normal:   return .green
        case .warning:  return .orange
        case .critical: return .red
        }
    }
}

/// A circular usage ring with the percent in the middle. Used for the session
/// hero. Fraction is 0...1.
struct RingGauge: View {
    let fraction: Double
    let color: Color
    var diameter: CGFloat = 84
    var lineWidth: CGFloat = 10

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.15), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -2) {
                Text("\(Int((fraction * 100).rounded()))")
                    .font(.system(size: diameter * 0.30, weight: .bold))
                    .monospacedDigit()
                Text("%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}

/// A compact horizontal usage bar for secondary (weekly) windows, optionally opened
/// up into the products that used it.
struct WindowRow: View {
    let window: UsageWindow
    var breakdown: WeeklyBreakdown?
    var readingAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(window.label).font(.caption)
                Spacer()
                Text("\(Int(window.percent.rounded()))%")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(window.severity.color)
            }
            ProgressView(value: window.fraction)
                .tint(window.severity.color)
            if let breakdown, breakdown.isCurrent(), !breakdown.visibleRows.isEmpty {
                ProductBreakdown(rows: breakdown.visibleRows,
                                 usedFraction: window.fraction,
                                 asOf: breakdown.lagTime(behind: readingAt))
                    // ProgressView pads its track; pull up so the wedge touches the bar.
                    .padding(.top, -8)
                    .padding(.bottom, 2)
            }
            if let reset = window.resetsAt {
                Text("resets \(Fmt.clockTime(reset)) · \(Fmt.countdown(to: reset))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Which products the used part of the weekly bar went to. The wedge fans out from
/// that used part to a full-width strip, so the strip reads as a magnified view of
/// it and not as a second limit.
struct ProductBreakdown: View {
    let rows: [ProductUsage]
    let usedFraction: Double
    /// Set only when the split is older than the percentages around it.
    var asOf: Date?

    private let gap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MagnifierWedge(topFraction: usedFraction)
                .fill(.quaternary)
                .frame(height: 14)
            strip.frame(height: 8)
            legend.padding(.top, 5)
            if let asOf {
                Text("Split as of \(Fmt.clockTime(asOf))")
                    .font(.caption2).foregroundStyle(.tertiary)
                    .padding(.top, 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week's usage by product")
        .accessibilityValue(rows.map { "\($0.name) \(percent($0.share))" }.joined(separator: ", "))
    }

    private var strip: some View {
        GeometryReader { geo in
            let widths = WeeklyBreakdown.segmentWidths(shares: rows.map(\.share),
                                                       total: geo.size.width, gap: gap, minimum: 3)
            HStack(spacing: gap) {
                ForEach(Array(zip(rows, widths)), id: \.0.id) { row, width in
                    Rectangle()
                        .fill(productColor(for: row.key))
                        .frame(width: width)
                        .help(detail(row))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16, alignment: .leading),
                            GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 3) {
            ForEach(rows) { row in
                HStack(spacing: 5) {
                    Circle().fill(productColor(for: row.key)).frame(width: 7, height: 7)
                    Text(row.name).lineLimit(1)
                    Text(percent(row.share)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.caption)
                .help(detail(row))
            }
        }
    }

    private func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }

    private func detail(_ row: ProductUsage) -> String {
        let base = "\(row.name): \(percent(row.share)) of this week's usage"
        return row.shareOfLimit.map { "\(base), \(percent($0)) of the limit" } ?? base
    }
}

/// A trapezoid from the filled part of the bar above to the full width below.
private struct MagnifierWedge: Shape {
    let topFraction: Double

    func path(in rect: CGRect) -> Path {
        let top = max(3, rect.width * min(1, max(0, topFraction)))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + top, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Product identity colors, kept clear of the severity colors. All pairs were checked
/// for contrast and color-vision separation in both modes. Products we don't know yet
/// show up in gray under the name Anthropic sends.
func productColor(for key: String) -> Color {
    switch key {
    case "claude_code": return adaptive(light: 0x0097A7, dark: 0x22B0BF)
    case "chat":        return adaptive(light: 0xA3195B, dark: 0xB8336F)
    case "cowork":      return adaptive(light: 0xA08A00, dark: 0xA89018)
    default:            return .gray
    }
}

private func adaptive(light: Int, dark: Int) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                       green: CGFloat((hex >> 8) & 0xFF) / 255,
                       blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    })
}
