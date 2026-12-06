import Charts
import PixelFocusCore
import SwiftUI

/// Energy saved per day, last 30 days: one series, so plain accent-colored bars (no legend; the
/// title names it), thin with rounded tops, a recessive axis, and the exact value on hover.
struct SavingsChart: View {
    let series: [(day: Date, wh: Double)]
    @State private var selected: Date?

    private var total: Double { series.reduce(0) { $0 + $1.wh } }
    private var hovered: (day: Date, wh: Double)? {
        guard let selected else { return nil }
        let cal = Calendar.current
        return series.first { cal.isDate($0.day, inSameDayAs: selected) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Saved per day, last 30 days").font(.callout)
                Spacer()
                if let h = hovered {
                    Text("\(h.day.formatted(.dateTime.month(.abbreviated).day())): \(EnergyFormat.format(h.wh))")
                        .font(.callout).monospacedDigit()
                } else {
                    Text("Total \(EnergyFormat.format(total))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            chart.frame(height: 110)
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var chart: some View {
        let base = Chart(series, id: \.day) { point in
            BarMark(x: .value("Day", point.day, unit: .day), y: .value("Energy saved (Wh)", point.wh), width: .ratio(0.7))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                .foregroundStyle(hovered.map { Calendar.current.isDate($0.day, inSameDayAs: point.day) } ?? true
                                 ? Color.accentColor : Color.accentColor.opacity(0.45))
                .accessibilityLabel(point.day.formatted(date: .abbreviated, time: .omitted))
                .accessibilityValue(EnergyFormat.format(point.wh))
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel { if let wh = v.as(Double.self) { Text(EnergyFormat.format(wh)) } }
                    .foregroundStyle(.secondary)
            }
        }
        if #available(macOS 14, *) {
            base.chartXSelection(value: $selected)
        } else {
            base
        }
    }
}
