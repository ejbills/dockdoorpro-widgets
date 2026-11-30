import DockDoorWidgetSDK
import SwiftUI

final class BluetoothBatteriesPlugin: WidgetPlugin, DockDoorWidgetProvider {
    var id: String { "bluetooth-batteries" }
    var name: String { "Bluetooth Batteries" }
    var iconSymbol: String { "battery.75percent" }
    var widgetDescription: String { "Battery levels of Bluetooth devices, including BLE devices like the MX Master, read in-process" }
    /// One model per widget instance, shared by the dock view and the panel.
    private var storedModel: BluetoothBatteriesModel?

    @MainActor
    private var model: BluetoothBatteriesModel {
        if let m = storedModel { return m }
        let m = BluetoothBatteriesModel()
        storedModel = m
        return m
    }

    var supportedOrientations: [WidgetOrientation] { [.horizontal, .vertical] }

    @MainActor
    func makeBody(size: CGSize, isVertical: Bool) -> AnyView {
        AnyView(BluetoothBatteriesView(size: size, isVertical: isVertical, model: model))
    }

    @MainActor
    func makePanelBody(dismiss: @escaping () -> Void) -> AnyView? {
        AnyView(BluetoothBatteriesPanelView(dismiss: dismiss, model: model))
    }
}
