import DockDoorWidgetSDK
import SwiftUI

struct BluetoothBatteriesPanelView: View {
    let dismiss: () -> Void
    let model: BluetoothBatteriesModel

    private var updatedText: String {
        guard let u = model.updated else { return "" }
        return "Updated " + u.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bluetooth Batteries").font(.headline)
            if model.devices.isEmpty {
                Text("No devices yet").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.devices) { d in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: d.symbol).frame(width: 18).foregroundStyle(.secondary)
                        Text(d.shortName).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text(d.label).font(.subheadline.monospacedDigit())
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(d.color.opacity(0.15))
                            Capsule().fill(d.color).frame(width: g.size.width * d.fraction)
                        }
                    }
                    .frame(height: 5)
                }
            }
            Text(model.status == "OK" ? updatedText : model.status).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 260)
        .onAppear { model.tick() }
    }
}
