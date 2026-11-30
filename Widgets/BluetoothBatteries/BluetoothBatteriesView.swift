import DockDoorWidgetSDK
import SwiftUI

struct BluetoothBatteriesView: View {
    let size: CGSize
    let isVertical: Bool
    let model: BluetoothBatteriesModel

    private var dim: CGFloat { min(size.width, size.height) }
    private var isExtended: Bool { isVertical ? size.height > size.width * 1.5 : size.width > size.height * 1.5 }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Group {
                if isExtended { extendedLayout } else { compactLayout }
            }
            .padding(8)
            .onAppear { model.tick() }
            .onChange(of: context.date) { model.tick() }
        }
    }

    private var compactLayout: some View {
        let d = model.lowest
        return ZStack {
            ring(d, diameter: dim * WidgetMetrics.contentScale, width: dim * WidgetMetrics.contentScale * 0.11)
            VStack(spacing: 0) {
                Image(systemName: d?.symbol ?? "battery.0percent")
                    .font(.system(size: dim * 0.15, weight: .semibold)).foregroundStyle(.secondary)
                Text(d?.label ?? "--")
                    .font(.system(size: dim * 0.15, weight: .bold, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
        }
    }

    private var extendedLayout: some View {
        let list = Array(model.devices.prefix(3))
        return Group {
            if list.isEmpty {
                compactLayout   // same "--" placeholder as the single slot, instead of a blank tile
            } else if isVertical {
                VStack(spacing: dim * WidgetMetrics.spacingScale) { ForEach(list) { mini($0, size: dim * 0.42) } }
            } else {
                HStack(spacing: dim * 0.08) { ForEach(list) { mini($0, size: dim * 0.62) } }
            }
        }
    }

    private func mini(_ d: BluetoothBatteryDevice, size: CGFloat) -> some View {
        ZStack {
            ring(d, diameter: size, width: size * 0.12)
            Image(systemName: d.symbol).font(.system(size: size * 0.32, weight: .semibold)).foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
    }

    private func ring(_ d: BluetoothBatteryDevice?, diameter: CGFloat, width: CGFloat) -> some View {
        let c = d?.color ?? .gray
        return ZStack {
            Circle().stroke(c.opacity(0.18), lineWidth: width)
            Circle().trim(from: 0, to: d?.fraction ?? 0)
                .stroke(c, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: max(diameter - width, 1), height: max(diameter - width, 1))
    }
}
