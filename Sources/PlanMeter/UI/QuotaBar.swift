import AppKit
import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

/// Usage fill on top, plus the "time pace" layer:
/// a subtle underlay showing how much of the quota window has elapsed and a
/// high-contrast vertical marker at that position. Usage fill to the right of
/// the marker means the account is burning quota faster than the clock.
struct QuotaBar: View {
    let usedFraction: Double
    let elapsedFraction: Double?
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let clampedUsed = min(max(usedFraction, 0), 1)
            let usedWidth = width * clampedUsed
            let elapsedWidth = elapsedFraction.map { width * min(max($0, 0), 1) }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.075))

                if let elapsedWidth, elapsedWidth > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.095))
                        .frame(width: elapsedWidth)
                }

                if usedWidth > 0 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.75), color],
                                startPoint: .leading,
                                endPoint: .trailing))
                        .frame(width: max(usedWidth, 3))
                }
            }
            .clipShape(Capsule())
            .overlay(alignment: .leading) {
                if let elapsedWidth {
                    let markerX = min(max(elapsedWidth - 1.75, 0), max(width - 3.5, 0))
                    ZStack {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.88))
                            .frame(width: 3.5, height: 13)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(0.75))
                            .frame(width: 1.5, height: 12)
                    }
                    .offset(x: markerX)
                }
            }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("已用 \(Int((usedFraction * 100).rounded()))%")
    }
}
