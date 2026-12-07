import AppKit
import SwiftUI
#if canImport(PlanMeterCore)
import PlanMeterCore
#endif

/// Renders the popover to a PNG offscreen. Used for visual smoke checks without
/// requiring Screen Recording permission.
/// Invoke with: PLANMETER_RENDER_PREVIEW=/tmp/planmeter.png PlanMeter
@MainActor
enum PreviewRenderer {
    static func render(to path: String, width: CGFloat = 380, height: CGFloat = 860) -> Bool {
        let now = Date()
        let store = UsageStore()
        store.loadDemoSnapshots(now: now)
        let displayOrder = ProviderID.allCases

        // ImageRenderer does not lay out ScrollView content offscreen, so the
        // preview renders the actual card stack directly.
        let content = VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("套餐额度")
                        .font(.system(size: 15, weight: .semibold))
                    Text("每 5 分钟刷新 · 刚刚更新")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().opacity(0.5)

            VStack(spacing: 8) {
                ForEach(displayOrder, id: \.self) { id in
                    if let snapshot = store.snapshots.first(where: { $0.id == id }) {
                        ProviderCard(
                            snapshot: snapshot,
                            now: now,
                            isRefreshing: false) {}
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Spacer(minLength: 0)
        }
        .frame(width: width, height: height, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.isOpaque = true

        guard let image = renderer.cgImage else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            return false
        }
    }
}
