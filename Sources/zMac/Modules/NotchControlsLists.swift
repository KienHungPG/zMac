import AppKit
import CoreBluetooth
import CoreLocation
import CoreWLAN
import IOBluetooth
import Observation
import SwiftUI

// Danh sách Wi-Fi và Bluetooth trong tab Điều khiển (bấm › trên ô). Model của mỗi trang chỉ sống khi trang đang mở
// (`QuickControls.go`): Wi-Fi quét một lần lúc mở (và khi bấm làm mới), Bluetooth nghe thông báo kết nối / ngắt của
// IOBluetooth trong lúc mở. Rời trang là bỏ hết.
// Tên mạng Wi-Fi: từ macOS 14 chỉ app có quyền Vị trí mới đọc được (không có thì tên là nil). zMac chỉ xin quyền,
// không đọc vị trí. Mật khẩu Wi-Fi chỉ đi thẳng vào CoreWLAN, không lưu.

// MARK: - Hàm thuần (có test)

/// Một điểm phát thấy khi quét.
struct WiFiScanItem: Equatable {
    var ssid: String
    var rssi: Int
    var secure: Bool
    /// Chỉ có kiểu doanh nghiệp (802.1X): cần tài khoản, vào bằng Cài đặt hệ thống.
    var enterprise: Bool
}

struct WiFiNetwork: Identifiable, Equatable {
    var id: String { ssid }
    var ssid: String
    var rssi: Int
    var secure: Bool
    var enterprise: Bool
    /// Đã lưu trên máy (macOS có mật khẩu).
    var known: Bool
    var current: Bool
}

enum WiFiList {
    /// Gộp các điểm phát cùng tên (giữ sóng mạnh nhất), bỏ mạng ẩn tên. Mạng đang dùng lên đầu, rồi mạng đã lưu, rồi
    /// sóng mạnh trước.
    static func build(_ items: [WiFiScanItem], known: Set<String>, current: String?) -> [WiFiNetwork] {
        var best: [String: WiFiScanItem] = [:]
        for i in items where !i.ssid.isEmpty {
            if let b = best[i.ssid], b.rssi >= i.rssi { continue }
            best[i.ssid] = i
        }
        return best.values
            .map { WiFiNetwork(ssid: $0.ssid, rssi: $0.rssi, secure: $0.secure, enterprise: $0.enterprise,
                               known: known.contains($0.ssid), current: $0.ssid == current) }
            .sorted { a, b in
                if a.current != b.current { return a.current }
                if a.known != b.known { return a.known }
                if a.rssi != b.rssi { return a.rssi > b.rssi }
                return a.ssid < b.ssid
            }
    }

    /// Mức sóng 0…1 cho icon wifi ba vạch.
    static func strength(rssi: Int) -> Double {
        if rssi >= -55 { return 1 }
        if rssi >= -67 { return 0.67 }
        if rssi >= -78 { return 0.34 }
        return 0.05
    }
}

/// Thiết bị Bluetooth đã ghép đôi.
struct BluetoothItem: Identifiable, Equatable {
    /// Địa chỉ đúng như IOBluetooth trả (dùng lại để tìm thiết bị khi bấm).
    var id: String
    var name: String
    var symbol: String
    var connected: Bool
    var battery: Int?

    /// Đang kết nối lên trước, rồi theo tên.
    static func sorted(_ items: [BluetoothItem]) -> [BluetoothItem] {
        items.sorted { a, b in
            if a.connected != b.connected { return a.connected }
            return a.name.lowercased() < b.name.lowercased()
        }
    }
}

// MARK: - Đọc từ hệ thống

extension WiFiScanItem {
    init?(_ n: CWNetwork) {
        guard let ssid = n.ssid, !ssid.isEmpty else { return nil }
        let open = n.supportsSecurity(.none) || n.supportsSecurity(.OWE) || n.supportsSecurity(.oweTransition)
        let personal: [CWSecurity] = [.WEP, .wpaPersonal, .wpaPersonalMixed, .wpa2Personal, .personal, .wpa3Personal,
                                      .wpa3Transition]
        let hasPersonal = personal.contains { n.supportsSecurity($0) }
        self.init(ssid: ssid, rssi: n.rssiValue, secure: !open, enterprise: !open && !hasPersonal)
    }
}

extension BluetoothItem {
    init?(_ d: IOBluetoothDevice, batteries: [String: Int]) {
        guard let address = d.addressString else { return nil }
        let name = d.name ?? address
        self.init(id: address, name: name, symbol: Self.symbol(d, name: name), connected: d.isConnected(),
                  battery: DeviceBattery.normalize(address: address).flatMap { batteries[$0] })
    }

    /// Icon theo tên (AirPods, chuột, bàn phím…), rồi theo lớp thiết bị Bluetooth.
    private static func symbol(_ d: IOBluetoothDevice, name: String) -> String {
        var kind = DeviceBattery.kind(name: name)
        let major = d.deviceClassMajor
        if kind == .other {
            if major == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio) {
                kind = .headphones
            } else if major == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorPeripheral) {
                // Hai bit cao của lớp phụ: 01 bàn phím, 10 chuột.
                switch d.deviceClassMinor & 0x30 {
                case 0x10: kind = .keyboard
                case 0x20: kind = .mouse
                default: break
                }
            }
        }
        if kind != .other { return DeviceBattery.symbol(kind: kind, name: name) }
        if major == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorPhone) { return "iphone" }
        if major == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorComputer) { return "laptopcomputer" }
        return "dot.radiowaves.left.and.right"
    }
}

// MARK: - Trang Wi-Fi

@MainActor @Observable
final class WiFiPage {
    enum Access { case allowed, notAsked, denied }

    private(set) var access: Access = .notAsked
    private(set) var networks: [WiFiNetwork] = []
    private(set) var scanning = false
    /// Mạng đang kết nối (CoreWLAN chặn tới khi xong, chạy trên luồng nền).
    private(set) var joining: String?
    /// Mạng đang hỏi mật khẩu.
    private(set) var passwordFor: WiFiNetwork?
    private(set) var message: String?
    /// Đang chờ trả lời hộp hỏi quyền Vị trí. Hộp hỏi nằm giữa màn hình, chuột rời notch để bấm: notch giữ mở
    /// (`NotchModule.holdsOpen`) để có quyền là danh sách hiện ngay. Tối đa 60 s.
    private(set) var awaitingPermission = false

    @ObservationIgnored private weak var controls: QuickControls?
    @ObservationIgnored private var location: LocationPermission?
    @ObservationIgnored private var permissionTimeout: DispatchWorkItem?
    /// CWNetwork theo tên, để kết nối (CoreWLAN cần đúng object lúc quét).
    @ObservationIgnored private var found: [String: CWNetwork] = [:]
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var closed = false

    init(controls: QuickControls) {
        self.controls = controls
    }

    func open() {
        let l = LocationPermission()
        l.onChange = { [weak self] in self?.accessChanged() }
        location = l
        accessChanged()
    }

    func close() {
        closed = true
        permissionTimeout?.cancel()
        permissionTimeout = nil
        awaitingPermission = false
        location?.onChange = nil
        location = nil
        found = [:]
    }

    private func accessChanged() {
        guard let location, !closed else { return }
        let was = access
        access = location.access
        if access != .notAsked { endAwaiting() }
        if access == .allowed && (was != .allowed || networks.isEmpty) { scan() }
    }

    /// Chưa hỏi: macOS hiện hộp hỏi quyền Vị trí. Đã từ chối: mở Quyền riêng tư → Dịch vụ định vị.
    func requestAccess() {
        if access == .denied {
            QuickControls.openSystemSettings("com.apple.preference.security?Privacy_LocationServices")
            return
        }
        awaitingPermission = true
        location?.request()
        permissionTimeout?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.endAwaiting() } }
        permissionTimeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
    }

    /// Đã trả lời (hoặc quá 60 s): thôi giữ notch, vài giây sau thu lại nếu chuột không ở trên notch.
    private func endAwaiting() {
        guard awaitingPermission else { return }
        awaitingPermission = false
        permissionTimeout?.cancel()
        permissionTimeout = nil
        ModuleManager.shared.module(NotchModule.self)?.releaseHold(after: 5)
    }

    /// `--diagnose`: quyền Vị trí của zMac và macOS có cho đọc tên mạng không (không in tên mạng).
    static func diagnose() -> String {
        // CoreLocation báo trạng thái thật qua delegate một lúc sau khi tạo: chờ tối đa 2 s.
        let probe = LocationPermission()
        var answered = false
        probe.onChange = { answered = true }
        let end = Date().addingTimeInterval(2)
        while !answered && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let status: String
        switch probe.status {
        case .authorizedAlways, .authorizedWhenInUse: status = "đã cho phép"
        case .notDetermined: status = "chưa hỏi"
        case .denied: status = "đã từ chối"
        case .restricted: status = "bị hạn chế"
        @unknown default: status = "không rõ"
        }
        let iface = CWWiFiClient().interface()
        let cached = iface?.cachedScanResults() ?? []
        return "quyền Vị trí: \(status)\(answered ? "" : " (CoreLocation chưa trả lời)"); tên mạng đang dùng: \(iface?.ssid() != nil ? "đọc được" : "bị giấu"); "
            + "mạng quét sẵn: \(cached.count), có tên: \(cached.filter { $0.ssid != nil }.count)"
    }

    /// Đưa kết quả quét trước (có ngay) lên, rồi quét mới (vài giây) trên luồng nền.
    func scan() {
        guard access == .allowed, controls?.wifi == true, !scanning, !closed else { return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let iface = CWWiFiClient().interface()
            let known = Set((iface?.configuration()?.networkProfiles.array ?? []).compactMap { ($0 as? CWNetworkProfile)?.ssid })
            let current = iface?.ssid()
            let cached = iface?.cachedScanResults() ?? []
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(cached, known: known, current: current, done: false) }
            }
            let fresh = (try? iface?.scanForNetworks(withName: nil)) ?? cached
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(fresh, known: known, current: current, done: true) }
            }
        }
    }

    private func apply(_ nets: Set<CWNetwork>, known: Set<String>, current: String?, done: Bool) {
        guard !closed else { return }
        if done { scanning = false }
        controls?.setCurrentSSID(current)
        var items: [WiFiScanItem] = []
        var map: [String: CWNetwork] = [:]
        for n in nets {
            guard let item = WiFiScanItem(n) else { continue }
            items.append(item)
            if let old = map[item.ssid], old.rssiValue >= n.rssiValue { continue }
            map[item.ssid] = n
        }
        guard !items.isEmpty || done else { return }
        found = map
        self.known = known
        networks = WiFiList.build(items, known: known, current: current)
    }

    /// Bấm một mạng: mạng đã lưu hoặc mạng mở thì vào luôn, mạng mới có khoá thì hỏi mật khẩu, mạng doanh nghiệp thì mở
    /// Cài đặt (cần tài khoản, chứng chỉ).
    func choose(_ n: WiFiNetwork) {
        guard !n.current, joining == nil else { return }
        if n.enterprise {
            QuickControls.openSystemSettings("com.apple.wifi-settings-extension")
            return
        }
        if n.secure && !n.known {
            passwordFor = n
            message = nil
            return
        }
        join(n, password: nil)
    }

    func join(_ n: WiFiNetwork, password: String?) {
        guard let found = found[n.ssid], joining == nil else { return }
        joining = n.ssid
        message = nil
        nonisolated(unsafe) let net = found   // chỉ dùng trên luồng nền dưới đây
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let iface = CWWiFiClient().interface()
            var ok = iface != nil
            do { try iface?.associate(to: net, password: password) } catch { ok = false }
            let current = iface?.ssid()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.joined(n, ok: ok, current: current, usedPassword: password != nil) }
            }
        }
    }

    private func joined(_ n: WiFiNetwork, ok: Bool, current: String?, usedPassword: Bool) {
        joining = nil
        controls?.setCurrentSSID(current)
        guard !closed else { return }
        if ok {
            passwordFor = nil
            known.insert(n.ssid)
            networks = WiFiList.build(networks.map { WiFiScanItem(ssid: $0.ssid, rssi: $0.rssi, secure: $0.secure, enterprise: $0.enterprise) },
                                      known: known, current: current)
        } else if n.secure {
            // Mạng đã lưu mà macOS không tự dùng mật khẩu cũ: hỏi mật khẩu.
            passwordFor = n
            message = usedPassword ? L("Không kết nối được. Kiểm tra mật khẩu rồi thử lại.", "Couldn't join. Check the password and try again.")
                                   : L("Nhập mật khẩu để kết nối.", "Enter the password to join.")
        } else {
            message = L("Không kết nối được “\(n.ssid)”.", "Couldn't join “\(n.ssid)”.")
        }
    }

    func cancelPassword() {
        passwordFor = nil
        message = nil
    }

    #if DEBUG
    static func preview(controls: QuickControls) -> WiFiPage {
        let p = WiFiPage(controls: controls)
        p.access = .allowed
        p.networks = WiFiList.build([
            WiFiScanItem(ssid: "Nhà Hùng 5G", rssi: -48, secure: true, enterprise: false),
            WiFiScanItem(ssid: "Nhà Hùng", rssi: -60, secure: true, enterprise: false),
            WiFiScanItem(ssid: "Cafe Sáng", rssi: -70, secure: false, enterprise: false),
            WiFiScanItem(ssid: "VNPT-3F2A", rssi: -74, secure: true, enterprise: false),
            WiFiScanItem(ssid: "Office-Staff", rssi: -81, secure: true, enterprise: true),
            WiFiScanItem(ssid: "iPhone của Minh", rssi: -66, secure: true, enterprise: false),
        ], known: ["Nhà Hùng"], current: "Nhà Hùng 5G")
        return p
    }

    func previewPassword() {
        passwordFor = networks.first { $0.ssid == "VNPT-3F2A" }
        message = L("Không kết nối được. Kiểm tra mật khẩu rồi thử lại.", "Couldn't join. Check the password and try again.")
    }
    #endif
}

/// Quyền Vị trí, chỉ để macOS cho đọc tên mạng Wi-Fi. Không bao giờ gọi startUpdatingLocation.
@MainActor
final class LocationPermission: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onChange: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
    }

    var status: CLAuthorizationStatus { manager.authorizationStatus }

    var access: WiFiPage.Access {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    func request() { manager.requestWhenInUseAuthorization() }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }
}

// MARK: - Trang Bluetooth

@MainActor @Observable
final class BluetoothPage {
    private(set) var devices: [BluetoothItem] = []
    /// Thiết bị đang kết nối / ngắt.
    private(set) var busy: String?
    private(set) var message: String?

    @ObservationIgnored private var watcher: BluetoothBatteryWatcher?
    @ObservationIgnored private var connector: BluetoothConnector?
    @ObservationIgnored private var closed = false

    func open() {
        let w = BluetoothBatteryWatcher()
        w.onChange = { [weak self] in self?.reload() }
        w.start()
        watcher = w
        reload()
    }

    func close() {
        closed = true
        watcher?.stop()
        watcher = nil
    }

    func reload() {
        guard !closed, CBManager.authorization == .allowedAlways else { return }
        // % pin lấy từ module Pin thiết bị nếu đang chạy (đã đọc sẵn, không hỏi thiết bị lần nữa).
        var batteries: [String: Int] = [:]
        for d in ModuleManager.shared.module(DevicesModule.self)?.devices ?? [] {
            if let a = d.address, let level = d.level { batteries[a] = level }
        }
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        devices = BluetoothItem.sorted(paired.compactMap { BluetoothItem($0, batteries: batteries) })
    }

    /// Đang kết nối thì ngắt, không thì kết nối (bất đồng bộ, IOBluetooth báo lại khi xong).
    func toggle(_ item: BluetoothItem) {
        guard busy == nil, let d = IOBluetoothDevice(addressString: item.id) else { return }
        message = nil
        if item.connected {
            if d.closeConnection() != kIOReturnSuccess {
                message = L("Không ngắt được “\(item.name)”.", "Couldn't disconnect “\(item.name)”.")
            }
            // Thông báo ngắt của IOBluetooth sẽ đọc lại; đọc thêm một lần sau 1 s phòng khi nó đến muộn.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.reload() }
            }
            return
        }
        busy = item.id
        let c = BluetoothConnector { [weak self] status in self?.connected(item, status: status) }
        connector = c
        if d.openConnection(c) != kIOReturnSuccess { connected(item, status: kIOReturnError) }
    }

    private func connected(_ item: BluetoothItem, status: IOReturn) {
        connector = nil
        busy = nil
        guard !closed else { return }
        if status != kIOReturnSuccess {
            message = L("Không kết nối được “\(item.name)”. Thiết bị có đang bật và ở gần không?",
                        "Couldn't connect “\(item.name)”. Is it on and nearby?")
        }
        reload()
    }

    #if DEBUG
    static func preview() -> BluetoothPage {
        let p = BluetoothPage()
        p.devices = BluetoothItem.sorted([
            BluetoothItem(id: "1", name: "AirPods Pro của Hùng", symbol: "airpodspro", connected: true, battery: 80),
            BluetoothItem(id: "2", name: "MX Master 3S", symbol: "computermouse", connected: true, battery: 55),
            BluetoothItem(id: "3", name: "Magic Keyboard", symbol: "keyboard", connected: false),
            BluetoothItem(id: "4", name: "JBL Flip 6", symbol: "headphones", connected: false),
            BluetoothItem(id: "5", name: "iPhone của Hùng", symbol: "iphone", connected: false),
        ])
        return p
    }
    #endif
}

/// Nhận `connectionComplete:status:` của `openConnection(_:)`. IOBluetooth có thể gọi ngoài main: chuyển về main.
final class BluetoothConnector: NSObject {
    private let done: @MainActor (IOReturn) -> Void

    init(done: @escaping @MainActor (IOReturn) -> Void) {
        self.done = done
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        let done = self.done
        DispatchQueue.main.async { MainActor.assumeIsolated { done(status) } }
    }
}

// MARK: - Giao diện

struct WiFiListView: View {
    let model: NotchSurface
    let controls: QuickControls
    let page: WiFiPage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlsPageHeader(title: "Wi-Fi", onBack: { controls.go(.main) }) {
                if let m = page.message, page.passwordFor == nil { ControlsMessage(text: m) }
                if page.scanning {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 18, height: 18)
                } else if page.access == .allowed && controls.wifi == true {
                    ControlsIconButton(symbol: "arrow.clockwise", help: L("Quét lại", "Scan again")) { page.scan() }
                }
                ControlsIconButton(symbol: "gearshape", help: L("Mở Cài đặt Wi-Fi", "Open Wi-Fi Settings")) {
                    QuickControls.openSystemSettings("com.apple.wifi-settings-extension")
                }
                if let on = controls.wifi { ControlsPowerSwitch(on: on, action: controls.toggleWiFi) }
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var content: some View {
        if controls.wifi != true {
            ControlsNotice(symbol: "wifi.slash", text: L("Wi-Fi đang tắt.", "Wi-Fi is off."))
        } else if page.access != .allowed {
            ControlsNotice(symbol: "location.fill",
                           text: L("macOS chỉ cho app thấy tên mạng Wi-Fi khi có quyền Vị trí. zMac chỉ dùng quyền này để hiện danh sách, không đọc vị trí của bạn.",
                                   "macOS only shows Wi-Fi names to apps with Location access. zMac uses it only for this list and never reads your location."),
                           button: page.access == .denied ? L("Mở Cài đặt", "Open Settings") : L("Cho phép", "Allow"),
                           action: page.requestAccess)
        } else if let n = page.passwordFor {
            WiFiPasswordView(model: model, page: page, network: n)
        } else if page.networks.isEmpty {
            ControlsNotice(symbol: "wifi", text: page.scanning ? L("Đang tìm mạng…", "Looking for networks…")
                                                               : L("Không thấy mạng nào.", "No networks found."))
        } else {
            ControlsGrid {
                ForEach(page.networks) { n in
                    ControlsListRow(title: n.ssid, selected: n.current, action: { page.choose(n) }) {
                        Image(systemName: "wifi", variableValue: WiFiList.strength(rssi: n.rssi))
                            .font(.system(size: 11, weight: .semibold))
                    } trailing: {
                        if page.joining == n.ssid {
                            ProgressView().controlSize(.mini)
                        } else if n.current {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ZTheme.blue.light)
                        } else if n.enterprise {
                            Image(systemName: "person.badge.key.fill").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                        } else if n.secure {
                            Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .help(Self.help(n))
                }
            }
        }
    }

    private static func help(_ n: WiFiNetwork) -> String {
        if n.current { return L("Đang dùng", "Connected") }
        if n.enterprise { return L("Mạng doanh nghiệp: kết nối trong Cài đặt", "Enterprise network: join in Settings") }
        if n.known { return L("Đã lưu, bấm để kết nối", "Saved, click to join") }
        return n.secure ? L("Bấm để nhập mật khẩu", "Click to enter the password") : L("Mạng mở, bấm để kết nối", "Open network, click to join")
    }
}

/// Ô mật khẩu ngay trong notch. Panel chỉ nhận bàn phím khi ô này đang hiện (`NotchSurface.acceptsKeyboard`).
private struct WiFiPasswordView: View {
    let model: NotchSurface
    let page: WiFiPage
    let network: WiFiNetwork
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("Mật khẩu cho “\(network.ssid)”", "Password for “\(network.ssid)”"), systemImage: "lock.fill")
                .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                SecureField(L("Mật khẩu", "Password"), text: $password)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.1)))
                    .focused($focused)
                    .onSubmit(join)
                    .onKeyPress(.escape) {
                        page.cancelPassword()
                        return .handled
                    }
                Button(action: join) {
                    Group {
                        if page.joining != nil { ProgressView().controlSize(.mini) } else { Text(L("Kết nối", "Join")) }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(Capsule().fill(ZTheme.blue.light))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(password.isEmpty || page.joining != nil)
                .opacity(password.isEmpty ? 0.5 : 1)
                Button(L("Huỷ", "Cancel")) { page.cancelPassword() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            if let m = page.message { ControlsMessage(text: m) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            // Lấy bàn phím ngay để gõ luôn, không phải bấm vào ô.
            DispatchQueue.main.async {
                model.takeKey()
                focused = true
            }
        }
        .onDisappear {
            password = ""
            model.releaseKey()
        }
    }

    private func join() {
        guard !password.isEmpty else { return }
        page.join(network, password: password)
    }
}

struct BluetoothListView: View {
    let controls: QuickControls
    let page: BluetoothPage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlsPageHeader(title: "Bluetooth", onBack: { controls.go(.main) }) {
                if let m = page.message { ControlsMessage(text: m) }
                ControlsIconButton(symbol: "gearshape", help: L("Ghép đôi thiết bị mới trong Cài đặt", "Pair a new device in Settings")) {
                    QuickControls.openSystemSettings("com.apple.BluetoothSettings")
                }
                if let on = controls.bluetooth { ControlsPowerSwitch(on: on, action: controls.toggleBluetooth) }
            }
            if controls.bluetooth != true {
                ControlsNotice(symbol: "antenna.radiowaves.left.and.right.slash", text: L("Bluetooth đang tắt.", "Bluetooth is off."))
            } else if page.devices.isEmpty {
                ControlsNotice(symbol: "dot.radiowaves.left.and.right",
                               text: L("Chưa ghép đôi thiết bị nào. Ghép đôi trong Cài đặt hệ thống.", "No paired devices. Pair one in System Settings."))
            } else {
                ControlsGrid {
                    ForEach(page.devices) { d in
                        ControlsListRow(title: d.name, selected: d.connected, action: { page.toggle(d) }) {
                            Image(systemName: d.symbol).font(.system(size: 11, weight: .semibold))
                        } trailing: {
                            if page.busy == d.id {
                                ProgressView().controlSize(.mini)
                            } else if let b = d.battery {
                                Text("\(b)%").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(b <= 20 ? Color(hex: 0xFF5F57) : .white.opacity(0.6))
                            }
                        }
                        .help(d.connected ? L("Đã kết nối, bấm để ngắt", "Connected, click to disconnect")
                                          : L("Bấm để kết nối", "Click to connect"))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Thành phần dùng chung của các trang

/// Hàng trên của một trang: ‹ tên trang, rồi các nút bên phải.
struct ControlsPageHeader<Trailing: View>: View {
    let title: String
    let onBack: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                    Text(title).font(.system(size: 13, weight: .bold))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Quay lại", "Back"))
            Spacer(minLength: 0)
            trailing
        }
        .frame(height: 22)
    }
}

/// Lưới hai cột cuộn được.
struct ControlsGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 6) {
                content
            }
        }
    }
}

/// Một dòng trong lưới: icon, tên, phần bên phải. Dòng đang chọn / đang kết nối có nền màu.
struct ControlsListRow<Leading: View, Trailing: View>: View {
    let title: String
    var selected = false
    let action: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading.frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? ZTheme.blue.light.opacity(hover ? 0.32 : 0.22) : .white.opacity(hover ? 0.12 : 0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct ControlsIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Công tắc tự vẽ: Toggle của hệ thống xám đi khi panel không phải key window (notch hầu như luôn vậy).
struct ControlsPowerSwitch: View {
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? ZTheme.blue.light : Color.white.opacity(0.22))
                Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.3), radius: 1)
            }
            .frame(width: 34, height: 20)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: on)
        .help(on ? L("Tắt", "Turn off") : L("Bật", "Turn on"))
    }
}

struct ControlsMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color(hex: 0xFF8A80))
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// Thông báo thay cho danh sách (Wi-Fi tắt, cần quyền…), có thể kèm một nút.
struct ControlsNotice: View {
    let symbol: String
    let text: String
    var button: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 24)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button, let action {
                Button(action: action) {
                    Text(button)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.85))
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(Capsule().fill(ZTheme.blue.light))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
    }
}
