import Testing
@testable import zMac

// Tab Điều khiển trên notch: chọn màn chỉnh độ sáng, đếm số notch đang hiện tab (gỡ listener khi không còn ai xem).
// Dùng số liệu mẫu (`previewSample`: màn 11 tích hợp, màn 12 TV), không đọc máy thật.

private final class Viewer {}

@MainActor @Test func brightnessTargetPrefersChoiceThenOwnScreen() {
    let c = QuickControls()
    c.previewSample()
    // Mặc định: màn của notch đang mở.
    #expect(c.target(own: 12)?.id == 12)
    // Màn của notch không chỉnh được (hoặc chưa biết): lùi về màn đầu tiên.
    #expect(c.target(own: 99)?.id == 11)
    #expect(c.target(own: nil)?.id == 11)
    // Người dùng chọn màn khác: thắng màn của notch.
    c.selectDisplay(12)
    #expect(c.target(own: 11)?.id == 12)
    #expect(c.page == .main)
}

@MainActor @Test func controlsResetOnlyWhenLastViewerLeaves() {
    let c = QuickControls()
    c.previewSample()
    let a = Viewer(), b = Viewer()
    c.show(on: a)
    c.show(on: b)
    c.selectDisplay(12)
    c.go(.outputs)
    // Một notch thu lại, notch kia vẫn đang xem: giữ nguyên.
    c.hide(on: a)
    #expect(c.displayChoice == 12)
    #expect(c.page == .outputs)
    // Ẩn lại notch đã ẩn: không tính hai lần.
    c.hide(on: a)
    #expect(c.page == .outputs)
    // Notch cuối cùng thu lại: về trang chính, bỏ màn đã chọn.
    c.hide(on: b)
    #expect(c.displayChoice == nil)
    #expect(c.page == .main)
}

@MainActor @Test func leavingListPageDropsItsModel() {
    let c = QuickControls()
    c.previewSample()
    c.go(.wifi)
    #expect(c.wifiPage != nil)
    c.go(.bluetooth)
    #expect(c.wifiPage == nil)
    #expect(c.bluetoothPage != nil)
    c.go(.main)
    #expect(c.bluetoothPage == nil)
}

// MARK: Danh sách Wi-Fi

private func item(_ ssid: String, _ rssi: Int, secure: Bool = true) -> WiFiScanItem {
    WiFiScanItem(ssid: ssid, rssi: rssi, secure: secure, enterprise: false)
}

@Test func wifiListMergesSameNameKeepingStrongest() {
    let list = WiFiList.build([item("Nhà", -80), item("Nhà", -50), item("Nhà", -70)], known: [], current: nil)
    #expect(list.count == 1)
    #expect(list.first?.rssi == -50)
}

@Test func wifiListDropsHiddenNetworks() {
    let list = WiFiList.build([item("", -40), item("Cafe", -60)], known: [], current: nil)
    #expect(list.map(\.ssid) == ["Cafe"])
}

@Test func wifiListOrdersCurrentThenSavedThenSignal() {
    let list = WiFiList.build([item("Mạnh", -40), item("Đã lưu", -75), item("Đang dùng", -80), item("Yếu", -85),
                               item("Vừa", -60)],
                              known: ["Đã lưu", "Đang dùng"], current: "Đang dùng")
    #expect(list.map(\.ssid) == ["Đang dùng", "Đã lưu", "Mạnh", "Vừa", "Yếu"])
    #expect(list[0].current && list[0].known)
    #expect(!list[2].known)
}

@Test func wifiStrengthHasThreeBarsAndAFloor() {
    #expect(WiFiList.strength(rssi: -45) == 1)
    #expect(WiFiList.strength(rssi: -55) == 1)
    #expect(WiFiList.strength(rssi: -56) == 0.67)
    #expect(WiFiList.strength(rssi: -70) == 0.34)
    // Sóng rất yếu vẫn còn một chút để icon không trống.
    #expect(WiFiList.strength(rssi: -95) > 0)
    #expect(WiFiList.strength(rssi: -95) < 0.34)
}

// MARK: Danh sách Bluetooth

@Test func bluetoothListPutsConnectedFirstThenByName() {
    let items = [
        BluetoothItem(id: "1", name: "magic Keyboard", symbol: "keyboard", connected: false),
        BluetoothItem(id: "2", name: "MX Master", symbol: "computermouse", connected: true, battery: 50),
        BluetoothItem(id: "3", name: "AirPods", symbol: "airpods", connected: false),
        BluetoothItem(id: "4", name: "Beats", symbol: "beats.headphones", connected: true),
    ]
    #expect(BluetoothItem.sorted(items).map(\.id) == ["4", "2", "3", "1"])
}
