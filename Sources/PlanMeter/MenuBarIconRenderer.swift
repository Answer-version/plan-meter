import AppKit
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

/// Renders a compact, high-DPI macOS template icon showing each enabled
/// provider's remaining quota as a vertical mini bar (22-26pt wide).
enum MenuBarIconRenderer {
    static func miniBarsImage(samples: [MiniBarSample]) -> NSImage {
        let count = max(samples.count, 1)
        let barWidth: CGFloat = 3.5
        let spacing: CGFloat = 2.0
        let horizontalPadding: CGFloat = 2.0
        let totalWidth = horizontalPadding * 2
            + CGFloat(count) * barWidth
            + CGFloat(max(count - 1, 0)) * spacing
        let height: CGFloat = 16.0
        let barHeight: CGFloat = 12.0
        let bottomY: CGFloat = (height - barHeight) / 2.0

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            for (index, sample) in samples.enumerated() {
                let x = horizontalPadding + CGFloat(index) * (barWidth + spacing)
                let trackRect = NSRect(x: x, y: bottomY, width: barWidth, height: barHeight)
                let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 1.2, yRadius: 1.2)

                // Subtle outline/track so empty or unavailable bars remain legible.
                NSColor.labelColor.withAlphaComponent(0.28).setFill()
                trackPath.fill()

                if let remaining = sample.remainingFraction {
                    let clamped = min(max(remaining, 0), 1)
                    if clamped > 0.02 {
                        let fillHeight = max(barHeight * clamped, 2.0)
                        let fillRect = NSRect(x: x, y: bottomY, width: barWidth, height: fillHeight)
                        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.2, yRadius: 1.2)
                        NSColor.labelColor.setFill()
                        fillPath.fill()
                    }
                } else {
                    // Center dot indicates loading / unavailable.
                    let dotRect = NSRect(x: x + 0.75, y: bottomY + barHeight / 2 - 1, width: 2, height: 2)
                    NSColor.labelColor.withAlphaComponent(0.55).setFill()
                    NSBezierPath(ovalIn: dotRect).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
