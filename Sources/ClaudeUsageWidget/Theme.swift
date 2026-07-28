import SwiftUI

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

/// A compact horizontal usage bar for secondary (weekly) windows.
struct WindowRow: View {
    let window: UsageWindow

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
            if let reset = window.resetsAt {
                Text("resets \(Fmt.clockTime(reset)) · \(Fmt.countdown(to: reset))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}
